import SwiftData
import SwiftUI

/// "Describe a new automation…" with the sparkle (30, A4), pinned at the bottom of the Automations
/// column (on iPhone, of the screen) while the list scrolls. Build turns the request into a draft;
/// with an empty field the sparkle opens a blank one (A5). Locked while a draft is open: Discard
/// or save it first.
struct AutomationPromptBar: View {
    @Bindable var builder: AutomationBuilder
    let room: RoomSnapshot
    let vocabulary: AutomationVocabulary
    let choice: AutomationModelChoice
    @FocusState.Binding var promptFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            TextField("Describe a new automation…", text: $builder.prompt, axis: .vertical)
                .lineLimit(1...4)
                .focused($promptFocused)
                .disabled(builder.draft != nil)
                .submitLabel(.go)
                .onSubmit { if builder.canBuild { build() } }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if builder.phase == .building {
                SquircleButton(label: "Stop", systemImage: "stop.fill",
                               look: .tinted(color: Theme.chipText, tint: Theme.chip)) { builder.stop() }
            } else {
                SquircleButton(label: builder.canStartBlank ? "New Automation" : "Build", systemImage: "sparkles", action: build)
                    .disabled(!builder.canBuild && !builder.canStartBlank)
            }
        }
        .padding(10)
        .groupCard()
    }

    private func build() {
        promptFocused = false
        if builder.canStartBlank {
            builder.startBlank()
        } else if builder.canBuild {
            builder.build(vocabulary: vocabulary, automations: room.automations, choice: choice)
        }
    }
}

/// While the model works: its badge and three shimmering lines, where the draft will appear.
struct BuildingCard: View {
    let choice: AutomationModelChoice

    @State private var phase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModelBadge(text: choice.label)
            ForEach([0.7, 0.9, 0.55], id: \.self) { width in
                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Theme.field)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Theme.aiTint)
                                .frame(width: geometry.size.width * 0.35)
                                .offset(x: phase ? geometry.size.width * 0.65 : 0)
                        }
                        .clipShape(.rect(cornerRadius: 6))
                        .frame(width: geometry.size.width * width)
                }
                .frame(height: 12)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupCard()
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: true)) { phase = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Building"))
    }
}

struct ModelBadge: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "sparkles")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.ai)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.aiTint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// One check line: a colored pill, then what it found.
/// A check under the draft: a colored symbol, a short label, and only what
/// needs naming: the other automations for Overlaps, the devices that don't respond for Device
/// Check, the reason for Can't Save.
struct CheckLine: View {
    let symbol: String
    let label: String
    let color: Color
    let text: String

    init(symbol: String, label: String, color: Color, text: String) {
        self.symbol = symbol
        self.label = label
        self.color = color
        self.text = text
    }

    init(_ check: AutomationCheck) {
        switch check.kind {
        case .ready:
            self.init(symbol: "checkmark.circle.fill", label: String(localized: "Device Check"), color: Theme.good, text: check.text)
        case .notResponding:
            self.init(symbol: "exclamationmark.triangle.fill", label: String(localized: "Device Check"), color: Theme.warning, text: check.text)
        case .overlaps:
            self.init(symbol: "exclamationmark.triangle.fill", label: String(localized: "Overlaps"), color: Theme.warning, text: check.text)
        case .cantSave:
            self.init(symbol: "xmark.octagon.fill", label: String(localized: "Can't Save"), color: Theme.over, text: check.text)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text("\(Text(label).fontWeight(.semibold))\(text.isEmpty ? "" : "  ")\(Text(text).foregroundStyle(.secondary))")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The open row (30, A6): a saved automation opened in place in its group, or a new draft at the
/// end of the list. Its tinted header is the row's own (icon, the name as the editable field with
/// the summary under it, Play, Pause and Stop or Draft); a tap on the header outside the icon, the
/// name field and the controls collapses it (30b), which drops unsaved edits as Cancel Changes does. Under it, the editor (12, A5): the model's
/// line with Regenerate, When, Only If and Do as chips that each open a popover, the checks, and
/// Discard or Cancel Changes, Save or Save Off and Turn On. Nothing explains itself in trailing text.
struct AutomationEditor: View {
    @Bindable var builder: AutomationBuilder
    let room: RoomSnapshot
    let store: any HomeStore
    let existing: RoomLights?
    let vocabulary: AutomationVocabulary
    let choice: AutomationModelChoice
    /// The saved automation it was opened from; nil for a new draft (or one no longer in the list).
    let automation: RoomAutomation?
    /// What starts it, where this room can't read that but it has a name (F3.29, T18).
    var startName: String?
    /// What that one is for in the room, for its icon (F3g, S11).
    var part: RoomPart?
    /// The room's pauses, each automation's own from every room (34).
    var pauses = AutomationPauses()
    /// False while a save or a Build runs.
    var canCollapse = true
    /// Collapses the row; the list asks first when there are unsaved edits.
    let collapse: () -> Void
    /// Its lock, in a room that has them (W2a, G8).
    var lockRow: AutomationLockRow?
    /// Delete Automation, where it can be (F3b, R14).
    var deleteRow: DeleteAutomationRow?
    /// The room only senses motion, so a Turn Off After is about the last of it (F30, M12).
    var isMotionRoom = false
    /// How often the lights went out on someone behind a shut door, before Vacant waited for it and since (F3.37, K12).
    var shutDoor: ShutDoorStory?

    @Environment(\.modelContext) private var context
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @State private var diagnosis: String?
    @State private var diagnosing = false

    /// The other automation of a shared scene, as the list calls it.
    private var sharedName: String {
        let other = room.automations.first { $0.id == automation?.sharedWith }
        return SharedScene.partnerName(of: part, other.flatMap { StandardKind.of($0.id, $0.draft, in: room.name, known: StandardSetStore.shared.choices(in: room.id).standard) })
    }

    var body: some View {
        // Not `Binding($builder.draft)`: that force-unwraps, and the chips and their popovers read it
        // once more after Discard or Build clears the draft, which crashed (12b). This one falls back
        // to the draft as it was while the card goes away.
        if let current = builder.draft {
            let draft = Binding<AutomationDraft>(get: { builder.draft ?? current }, set: { builder.draft = $0 })
            let names = (store.automationNames ?? [:]).filter { $0.key != draft.wrappedValue.triggerID }.map(\.value)
            let checks = AutomationChecks.lines(for: draft.wrappedValue, in: vocabulary, others: room.automations, otherNames: names)
            // A save HomeKit refused shows first, and doesn't stop trying again.
            let shown = (builder.saveFailure.map { [AutomationCheck(kind: .cantSave, text: $0)] } ?? []) + checks
            VStack(alignment: .leading, spacing: 0) {
                header(draft)
                // Without a start this app can see, the note says why it's as it is (F3g, N6).
                if draft.wrappedValue.hasUnseenStart { UnseenStartNote() } else { lockRow }
                modelLine
                if part == .secondaryLights { section("Come On") { comeOn(draft) } }
                if isMotionRoom, let minutes = draft.wrappedValue.turnOffAfterMinutes, draft.wrappedValue.startsWithMotion(vocabulary) {
                    section("Off After the Last Motion") {
                        QuietPicker(minutes: Binding(get: { minutes }, set: { draft.wrappedValue.turnOffAfterMinutes = $0 }), saved: automation?.draft?.turnOffAfterMinutes, pauses: StandardSetStore.shared.uses[room.id]?.pauses)
                    }
                }
                section("When", add: {
                    // A blank draft: + Add, as on Only If and Do (A5).
                    if draft.wrappedValue.hasNoStart { AddStartMenu(draft: draft, vocabulary: vocabulary) }
                }) {
                    if draft.wrappedValue.hasUnseenStart {
                        AddStartMenu(draft: draft, vocabulary: vocabulary, isChoosing: true)
                            .font(.subheadline.weight(.semibold))
                            .tint(Theme.accent)
                    } else if !draft.wrappedValue.hasNoStart { WhenChips(draft: draft, vocabulary: vocabulary, startName: startName) }
                }
                section("Only If", add: { AddConditionMenu(draft: draft, vocabulary: vocabulary) }) {
                    ConditionChips(draft: draft, vocabulary: vocabulary)
                }
                section("Do", add: {
                    if let scene = draft.wrappedValue.lockedScene {
                        // Its actions are a scene this app doesn't own: named, not changed here.
                        Label(scene, systemImage: sceneSymbol(scene))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Scene, \(scene)"))
                    } else {
                        AddStepMenu(draft: draft, vocabulary: vocabulary)
                    }
                }) {
                    StepRows(draft: draft, vocabulary: vocabulary, sceneSymbol: sceneSymbol(draft.wrappedValue.lockedScene ?? draft.wrappedValue.sceneName))
                    // Its scene is the other one's too (F3o, Q5).
                    if automation?.sharedWith != nil {
                        Text("Shared with \(sharedName). A change here changes both.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let shutDoor { ShutDoorCounts(story: shutDoor).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 8) }
                // Device Check sits in the bottom bar; Can't Save and
                // Overlaps stay here, above it. No lines between rows: spacing separates them.
                let lines = shown.filter { !$0.isDeviceCheck }
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(lines) { check in
                            CheckLine(check)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                if AppRole.current == .setup, builder.saveFailure != nil, let triggerID = draft.wrappedValue.triggerID {
                    diagnoseRow(triggerID: triggerID)
                }
                buttons(canSave: AutomationChecks.canSave(checks), deviceCheck: checks.first(where: \.isDeviceCheck))
                if let deleteRow {
                    Divider().overlay(Theme.rowDivider)
                    deleteRow
                }
            }
            .onChange(of: AutomationText.describe(draft.wrappedValue, in: vocabulary)) {
                builder.refreshSummary(vocabulary: vocabulary, choice: choice)
            }
        }
    }

    private func sceneSymbol(_ name: String?) -> String {
        SceneIcons.shared.symbol(named: name, in: room, isVacuum: { RoomLightsEditing.choices(of: existing).isVacuum($0) }, part: part)
    }

    /// Any Time or When Dark, for the accent lights (F3g, N2): one tap, with the rest of Only If as it is.
    private func comeOn(_ draft: Binding<AutomationDraft>) -> some View {
        let dark = StandardRoom.darkCondition(room, known: StandardSetStore.shared.choices(in: room.id).standard, vocabulary)
        return ComeOnPicker(inDark: Binding(get: { draft.wrappedValue.waitsForDark(vocabulary) }, set: { draft.wrappedValue.waitForDark($0, by: dark, vocabulary) }))
    }

    /// 15e: shown after a refused save, Setup only. The text is for a screenshot.
    private func diagnoseRow(triggerID: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                diagnosing = true
                Task {
                    diagnosis = await store.diagnoseSave(triggerID: triggerID) ?? String(localized: "Only on a real home.")
                    diagnosing = false
                }
            } label: {
                Label("Diagnose Save", systemImage: "stethoscope")
            }
            .font(.subheadline.weight(.semibold))
            .tint(Theme.accent)
            .disabled(diagnosing)
            if diagnosing { ProgressView().controlSize(.small) }
            if let diagnosis {
                Text(diagnosis)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    /// The row's header, tinted while open: the same icon, name and summary as the folded row, the
    /// name now the field to change it (no second name field below). A saved automation's icon
    /// opens its icon picker (34); grayed while it's paused or stopped, as in the list.
    private func header(_ draft: Binding<AutomationDraft>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let automation {
                AutomationIconButton(automation: automation, part: part, active: running)
            } else {
                IconSquare(systemImage: draft.wrappedValue.group.systemImage, color: Theme.accent, tint: Theme.selection,
                           active: false, size: 32)
            }
            VStack(alignment: .leading, spacing: 1) {
                TextField("Name", text: draft.name)
                    .font(.subheadline.weight(.semibold))
                    // Grayed while paused or stopped, as in the folded and closed rows (34).
                    .foregroundStyle(running ? .primary : .secondary)
                    .textInputAutocapitalization(.words)
                    .frame(minHeight: 32)
                summaryText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if automation?.draft?.hasUnseenStart == true {
                UnseenStartMark(size: 32)
            } else if let automation {
                AutomationControls(automation: automation, store: store, existing: existing, pauses: pauses)
                    .frame(minHeight: 32)
            } else if draft.wrappedValue.triggerID == nil {
                DraftMark()
                    .frame(minHeight: 32)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.selection)
        // A tap anywhere on the header but the icon, the name field and the controls closes it
        // (30b): they keep their own taps.
        .contentShape(.rect)
        .onTapGesture { if canCollapse { collapse() } }
        .accessibilityAction(named: Text("Collapse")) { if canCollapse { collapse() } }
    }

    /// Whether the opened automation is on (Play); a new draft counts as running, so its name isn't grayed.
    private var running: Bool {
        automation.map { AutomationLogic.state(of: $0, pauses: pauses) == .running } ?? true
    }

    /// What it does, under the name, as in the folded rows.
    @ViewBuilder private var summaryText: some View {
        if let text = builder.currentSummary(vocabulary: vocabulary) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if builder.summarizing {
            Text("Writing…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func section<Chips: View>(_ title: LocalizedStringKey, @ViewBuilder chips: () -> Chips) -> some View {
        section(title, add: { EmptyView() }, chips: chips)
    }

    private func section<Add: View, Chips: View>(_ title: LocalizedStringKey, @ViewBuilder add: () -> Add,
                                                 @ViewBuilder chips: () -> Chips) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                add()
                    .font(.footnote.weight(.medium))
                    .tint(Theme.accent)
            }
            chips()
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    /// The model's line after Build ("Private Cloud · 2.1 s"), and Regenerate for the summary.
    @ViewBuilder private var modelLine: some View {
        let regenerates = builder.currentSummary(vocabulary: vocabulary) != nil || builder.summarizing
        if builder.modelLine != nil || regenerates {
            HStack(alignment: .center, spacing: 8) {
                if let line = builder.modelLine {
                    ModelBadge(text: line)
                }
                Spacer(minLength: 8)
                if regenerates {
                    Text("Summary")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    SquircleButton(label: "Regenerate", systemImage: "arrow.clockwise") {
                        builder.refreshSummary(vocabulary: vocabulary, choice: choice, regenerate: true, waits: false, context: context)
                    }
                    .disabled(builder.summarizing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
    }

    /// Cancel on the left, Save on the right, Device Check centered between them.
    private func buttons(canSave: Bool, deviceCheck: AutomationCheck?) -> some View {
        CenteredBarLayout(spacing: 8) {
            // Only clears the card: an opened automation is left as it is in HomeKit, so it's an
            // X, not a trash can. The trash is for a new draft.
            if builder.draft?.triggerID == nil {
                SquircleButton(label: "Discard Draft", systemImage: "trash",
                               look: .tinted(color: Theme.over, tint: Theme.overBackground)) { builder.discard() }
                    .disabled(builder.saving)
            } else {
                SquircleButton(label: "Cancel Changes", systemImage: "xmark",
                               look: .tinted(color: Theme.chipText, tint: Theme.chip)) { builder.discard() }
                    .disabled(builder.saving)
            }
            if let deviceCheck {
                DeviceCheckItem(check: deviceCheck)
            }
            // One subview for the layout: the spinner and the save buttons together.
            HStack(spacing: 8) {
                if builder.saving { ProgressView().controlSize(.small) }
                switch AutomationBuilder.SaveButtons.for(builder.draft, automations: room.automations) {
                case .saveOffOrTurnOn:
                    SquircleButton(label: "Save Off", systemImage: "square.and.arrow.down", showsTitle: true) { save(enable: false) }
                    SquircleButton(label: "Turn On", systemImage: "power", look: .filled, showsTitle: true) { save(enable: true) }
                case .save(let keepsOn):
                    // Icon only, like Cancel beside it.
                    SquircleButton(label: "Save", systemImage: "checkmark", look: .filled) { save(enable: keepsOn) }
                }
            }
            .tint(Theme.accent)
            .disabled(!canSave || builder.saving || suggestions?.isBusy == true)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func save(enable: Bool) {
        Task { await builder.save(enable: enable, store: store, vocabulary: vocabulary, choice: choice, context: context, suggestions: suggestions) }
    }
}

/// When a room's accent lights come on (F3g, N2): in the dashed row, and on the open automation.
struct ComeOnPicker: View {
    @Binding var inDark: Bool

    var body: some View {
        Picker("Accent lights", selection: $inDark) {
            Text("Any Time").tag(false)
            Text("When Dark").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// How long after the last motion it turns off, with what that would be like on a usual day (F30, M12, M13).
struct QuietPicker: View {
    @Binding var minutes: Int
    /// What it is without this change.
    let saved: Int?
    /// Nil until the room's motion was read.
    let pauses: MotionPauses?

    static let usual = [10, 15, 30]
    /// Its own is among them, where it's another, also while a different one is picked.
    static func choices(_ minutes: Int, saved: Int? = nil) -> [Int] { Set(usual + [minutes, saved].compactMap(\.self)).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Four don't fit side by side at the largest sizes.
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented)
                picker.pickerStyle(.menu)
            }
            if let text = pauses?.text(after: minutes) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var picker: some View {
        Picker("Off After the Last Motion", selection: $minutes) {
            ForEach(Self.choices(minutes, saved: saved), id: \.self) { Text("\($0) min").tag($0) }
        }
        .labelsHidden()
    }
}

/// Whether the shades close at sunset, or at a time (F3.19, D5).
struct ShutPicker: View {
    @Binding var isAtSunset: Bool

    var body: some View {
        Picker("When it closes", selection: $isAtSunset) {
            Text("At Sunset").tag(true)
            Text("At a Time").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// In place of Play, Pause and Stop on one that HomeKit gives without a start (F3g, N6).
struct UnseenStartMark: View {
    let size: CGFloat

    var body: some View {
        IconSquare(systemImage: "exclamationmark.triangle.fill", color: Theme.warning, tint: Theme.warningBackground, active: true, size: size)
            .accessibilityElement()
            .accessibilityLabel(Text(AutomationMapping.unseenStart))
    }
}

/// The same, said on the open row. It never says it doesn't run: Apple Home can have a start that
/// HomeKit leaves out here (N8).
struct UnseenStartNote: View {
    var body: some View {
        CheckLine(symbol: "exclamationmark.triangle.fill", label: String(localized: "No Start Here"), color: Theme.warning,
                  text: String(localized: "This app can’t see what starts this. Look in Apple Home before you change it: a start you choose here takes the place of any it has there."))
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

/// The end of an open automation's row (F3b, R14, R15): it asks first, and says what goes with it.
struct DeleteAutomationRow: View {
    /// Worked out as it's tapped.
    let deletion: () -> AutomationDeletion
    let isEnabled: Bool
    let isDeleting: Bool
    /// Why HomeKit didn't (R16).
    let failure: String?
    let delete: (AutomationDeletion) -> Void

    @State private var asked: AutomationDeletion?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failure {
                CheckLine(symbol: "xmark.octagon.fill", label: String(localized: "Not Deleted"), color: Theme.over, text: failure)
                    .padding(.top, 10)
            }
            Button(role: .destructive) { asked = deletion() } label: {
                HStack(spacing: 8) {
                    if isDeleting { ProgressView().controlSize(.small) } else { Image(systemName: "trash") }
                    Text("Delete Automation")
                }
                .font(.subheadline)
                .foregroundStyle(Theme.over)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled || isDeleting)
            .confirmationDialog(asked?.title ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
                                titleVisibility: .visible, presenting: asked) { deletion in
                Button("Delete Automation", role: .destructive) { delete(deletion) }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.message) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 2)
    }
}

/// Device Check in the bottom bar: its symbol and label, just the symbol
/// where the bar is too narrow for both. A tap says what it found: the devices that don't
/// respond, or that all do.
struct DeviceCheckItem: View {
    let check: AutomationCheck
    @State private var showsDetail = false

    var body: some View {
        let line = CheckLine(check)
        let label = ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Image(systemName: line.symbol).foregroundStyle(line.color)
                Text(line.label).lineLimit(1)
            }
            Image(systemName: line.symbol).foregroundStyle(line.color)
        }
        .font(.footnote.weight(.semibold))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        // Always a button, so where only the symbol fits, a tap still says what it means.
        let detail = check.text.isEmpty ? String(localized: "All devices respond") : check.text
        Button { showsDetail = true } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(line.label))
            .accessibilityValue(Text(detail))
            .popover(isPresented: $showsDetail) {
                CheckLine(symbol: line.symbol, label: line.label, color: line.color, text: detail)
                    .popoverContent(width: 280)
            }
    }
}

/// The first subview at the leading edge, the last at the trailing edge, and one between them
/// centered on the bar, or moved over to stay clear of a wide side. It gets only the room between
/// the two, so a `ViewThatFits` in it can fall back to something shorter.
struct CenteredBarLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: proposal.width ?? natural, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let leading = subviews.first else { return }
        let start = leading.sizeThatFits(.unspecified)
        leading.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(start))
        guard subviews.count > 1, let trailing = subviews.last else { return }
        let end = trailing.sizeThatFits(.unspecified)
        trailing.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(end))
        guard subviews.count == 3 else { return }
        let middle = subviews[1]
        let low = bounds.minX + start.width + spacing
        let high = bounds.maxX - end.width - spacing
        let room = max(high - low, 0)
        let size = middle.sizeThatFits(ProposedViewSize(width: room, height: nil))
        let width = min(size.width, room)
        let x = min(max(bounds.midX - width / 2, low), high - width)
        middle.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                     proposal: ProposedViewSize(width: width, height: size.height))
    }
}
