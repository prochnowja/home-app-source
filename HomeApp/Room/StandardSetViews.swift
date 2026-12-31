import SwiftUI

// W2a - Standard Set: the purple rows in a room's groups, and the line after one (H1 to H7, H21 to
// H23). Suggest Changes' rows look the same (`SuggestionCard`). Nothing here writes to the home; a
// row's button hands its plan to `StandardSetStore.make`, and Add to `StandardSetStore.add`.

/// A folded row: dashed, with the sparkle, its title, Add and × (H21, H23; W3, A1). The rest of it
/// opens it.
struct PurpleRow: View {
    let title: String
    /// What Add changes besides, where it writes at once (F3b, R8).
    var detail: String?
    /// What it's about, for VoiceOver, where the title doesn't say.
    var about: String?
    var isEnabled = true
    /// Nothing else is being written, here or in another room.
    var canAdd = true
    /// Add changes the home. Otherwise it opens the row, for what there is to know first (W3, A3).
    let addsNow: Bool
    /// It's being written, from its Add (W3, A4).
    var isAdding = false
    let open: () -> Void
    let add: () -> Void
    let dismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var side = 44.0

    private var spoken: String { ([title, about, detail] as [String?]).compactMap(\.self).joined(separator: ", ") }
    /// As big as the button it stands in for.
    private var buttonSide: CGFloat { min(max(side, 44), 56) }

    var body: some View {
        // At the largest sizes the two go under the title, so it's never squeezed (W3, A6).
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button(action: open) {
                HStack(spacing: 10) {
                    IconSquare(systemImage: "sparkles", color: Theme.ai, tint: Theme.aiTint, active: true, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Suggestion: \(spoken)"))
            .accessibilityHint("Shows what would change")
            HStack(spacing: 8) {
                if isAdding {
                    ProgressView().frame(width: buttonSide, height: buttonSide).accessibilityLabel(Text("Saving"))
                } else {
                    SquircleButton(label: "Add", systemImage: "plus", look: .tinted(color: .white, tint: Theme.aiFill), action: add)
                        .accessibilityLabel(Text("Add \(spoken)"))
                        .accessibilityHint(addsNow ? Text("Changes your home") : Text("Shows what would change"))
                        .disabled(!canAdd)
                }
                SquircleButton(label: "Dismiss", systemImage: "xmark", look: .tinted(color: .secondary, tint: Theme.off), action: dismiss)
                    .accessibilityLabel(Text("Dismiss \(spoken)"))
            }
            // Never under 44 points, however small the text is.
            .dynamicTypeSize(.large...)
        }
        .disabled(!isEnabled)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .overlay {
            RoundedRectangle(cornerRadius: PurpleCard.corner, style: .continuous)
                .strokeBorder(Theme.ai.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .allowsHitTesting(false)
        }
    }
}

/// What an opened row is on, and its parts.
enum PurpleCard {
    static let corner: CGFloat = 13
}

extension View {
    /// An opened row's violet background.
    func purpleCard() -> some View {
        padding(12).background(Theme.aiTint, in: RoundedRectangle(cornerRadius: PurpleCard.corner, style: .continuous))
    }

    /// A box on it.
    func purpleBox() -> some View {
        fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

/// An opened row's title, which folds it.
struct PurpleHeader: View {
    let title: String
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            HStack(spacing: 6) {
                // Both symbols stop growing before the title does, so its longest word fits a phone.
                Image(systemName: "sparkles").dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.ai)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityHint("Folds it")
    }
}

/// "What Changes", folded until it's tapped (H5).
struct WhatChanges<Content: View>: View {
    var title: LocalizedStringKey = "What Changes"
    @Binding var isShown: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy) { isShown.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isShown ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
                }
                .foregroundStyle(Theme.ai)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isShown ? Text("Expanded") : Text("Collapsed"))
            if isShown { content }
        }
    }
}

/// The two buttons of an opened row: what it does, filled violet (H6), and the other beside it.
struct PurpleButton: View {
    let title: Text
    var isMain = false
    var isOn = true
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Button(action: action) {
            title
                .font(.subheadline.weight(.semibold))
                // At the largest sizes "Add Automation" is wider than a phone's card.
                .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                .foregroundStyle(!isOn ? Color.secondary : isMain ? .white : .primary)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(!isOn ? Theme.off : isMain ? Theme.aiFill : Theme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
    }
}

/// A chip on an opened row that opens what changes it.
struct PurpleChip: View {
    let text: String
    let isEditing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .fontWeight(.medium)
                .foregroundStyle(Theme.ai)
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
                .background(Theme.aiTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.vertical, 8)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityHint(isEditing ? Text("Closes what changes it") : Text("Changes it"))
    }
}

/// A new light by name with the level it comes on at, which a tap opens a stepper for (F49, B4).
struct NewLightLevel: View {
    let light: StandardPlan.Light
    let level: Int
    var sign: String?
    var why: String?
    let set: (Int) -> Void

    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RoomFlowLayout(spacing: 6, lineSpacing: 4) {
                if let sign { Text(verbatim: sign).fontWeight(.semibold).foregroundStyle(Theme.good).frame(minHeight: 28).accessibilityHidden(true) }
                Text(verbatim: light.name).fontWeight(why == nil ? .regular : .medium).frame(minHeight: 28)
                PurpleChip(text: "\(level)%", isEditing: isEditing) { withAnimation(.snappy) { isEditing.toggle() } }
                    .accessibilityLabel(Text("\(light.name), brightness, \(level)%"))
                if let now = light.now { Text(verbatim: now).font(.footnote).foregroundStyle(.secondary).frame(minHeight: 28) }
            }
            if let why { Text(verbatim: why).font(.footnote).foregroundStyle(.secondary) }
            if isEditing {
                Stepper(value: Binding(get: { level }, set: { new in set(new) }), in: 5...100, step: 5) { Text(verbatim: "\(level)%") }
                    .accessibilityLabel(Text("\(light.name), brightness"))
                    .accessibilityValue(Text(verbatim: "\(level)%"))
            }
        }
    }
}

/// Whether a light is in it.
struct IncludeSquare: View {
    let name: String
    let isIncluded: Bool
    let toggle: () -> Void

    var body: some View {
        SquircleButton(label: "Include", systemImage: isIncluded ? "checkmark" : "plus",
                       look: isIncluded ? .tinted(color: .white, tint: Theme.aiFill) : .tinted(color: .secondary, tint: Theme.off)) {
            withAnimation(.snappy) { toggle() }
        }
        .accessibilityLabel(Text("Include \(name)"))
        .accessibilityValue(isIncluded ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

extension StandardPlan {
    var makeTitle: String {
        switch row {
        case .convert: isBedrooms ? String(localized: "Move to a Scene") : String(localized: "Convert")
        case .lightsOff, .lightsOn, .fansOff: String(localized: "Set Up")
        case .add, .goodMorning, .quietPurifier, .oneVacant, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .vacantDoor, .splitLights, .sceneTime, .goByTV, .lockUp, .types: String(localized: "Add")
        case .darkLights: new == nil && !changes.isEmpty ? String(localized: "Use Light Level") : String(localized: "Add")
        case .fansLonger, .fansBedtime, .startDay, .matchHours: String(localized: "Change Hours")
        case .moveLights, .moveAccents: String(localized: "Move")
        case .oneScene: String(localized: "Use One Scene")
        case .matchTemplate: String(localized: "Match")
        case .purifierAuto: String(localized: "Set to Auto")
        case .nightHumidifier: String(localized: "Run Only at Night")
        case .nightLights: String(localized: "Take Out")
        case .lightLevel: String(localized: "Use Light Level")
        case .doorShut: String(localized: "Keep Off")
        case .lockTime: String(localized: "Change Time")
        case .dayBreak: String(localized: "Save")
        }
    }

    /// It adds an automation, so the list's line goes above it (H22).
    var isNew: Bool { row.setsUp != nil }

    /// Only the hours of the room's Turn Off Fans change (W3, K14, K22).
    var isHoursOnly: Bool {
        switch row {
        case .fansLonger, .fansBedtime: true
        case .convert, .lightsOff, .lightsOn, .fansOff, .add, .goodMorning, .darkLights, .quietPurifier, .oneVacant, .startDay, .matchHours, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .splitLights, .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .sceneTime, .lockUp, .lockTime, .dayBreak, .types: false
        }
    }
}

/// The opened row: what will happen, everything it would make, change or turn off, and its button
/// (H5, G23).
struct StandardRowCard: View {
    let plan: StandardPlan
    let vocabulary: AutomationVocabulary
    let isWriting: Bool
    /// Nothing else is being written.
    let canWrite: Bool
    let tweak: ((inout StandardTweak) -> Void) -> Void
    let make: () -> Void
    let fold: () -> Void
    let dismiss: () -> Void
    let editScene: (SceneEditorRequest) throws(SceneEditorModel.Unavailable) -> Void

    /// Until it's tapped, open where it has a level to see (F49, B4).
    @State var showsChanges: Bool?
    @State private var editsHours = false
    @State private var showsLimit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PurpleHeader(title: plan.title, fold: fold)
            if !said.isEmpty { text(said.joined(separator: " ")) }
            if let caution { text(caution).foregroundStyle(.secondary) }
            if plan.row.isForLocks {
                // Only the time, for one that has one to pick (F3.32, W5).
                if case .lockUp = plan.row, !isLeaving { LockUpTime(plan: plan, tweak: tweak) }
            } else if plan.isBedrooms {
                // Whose bedtime it is, as with the locks (F3.38, E8).
                if plan.row == .types(.bedtime), plan.typeKind != nil { LockUpTime(plan: plan, tweak: tweak) }
                BedroomRowChanges(plan: plan, tweak: tweak)
            } else if case .convert = plan.row {
                text(String(localized: "When it runs and what it does stay the same. This can’t be undone.")).foregroundStyle(.secondary)
                Button { showsLimit = true } label: {
                    Text("About Apple’s Limit").foregroundStyle(Theme.ai).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showsLimit) { AppleLimitNote().popoverContent(width: 340) }
            } else {
                WhatChanges(isShown: Binding(get: { showsChanges ?? plan.hasNewLevel }, set: { showsChanges = $0 })) { changes }
            }
            if let note = plan.morning { MorningNoteView(note: note, color: Theme.ai, edit: editScene).purpleBox() }
            buttons
        }
        .font(.subheadline)
        .purpleCard()
        .disabled(isWriting)
    }

    /// What to know about everyone leaving is said last, on its own (F3.33, E2).
    private var isLeaving: Bool { if case .lockUp(let up) = plan.row { up.isLeaving } else { false } }
    private var said: [String] { isLeaving ? plan.say.dropLast() : plan.say }
    private var caution: String? { isLeaving ? plan.say.last : nil }

    // MARK: What Changes

    @ViewBuilder private var changes: some View {
        if plan.isNew || plan.isHoursOnly {
            VStack(alignment: .leading, spacing: 4) {
                if let kind = plan.row.setsUp { line("+", String(localized: "Adds \(kind.shortName)")) } else {
                    text(String(localized: "Changes when \(StandardKind.fansOff.shortName) runs"))
                }
                RoomFlowLayout(spacing: 6, lineSpacing: 6) {
                    Text(plan.isOccupied ? "When someone comes in," : "When the room is empty,").frame(minHeight: 28)
                    PurpleChip(text: SuggestionText.hours(plan.hours), isEditing: editsHours) { withAnimation(.snappy) { editsHours.toggle() } }
                        .accessibilityLabel(Text("Hours, \(SuggestionText.hours(plan.hours))"))
                    if let dark = darkText { Text(dark).frame(minHeight: 28) }
                }
                if editsHours { hourPickers(plan.hours ?? StandardRoom.usualHours) }
                ForEach(plan.notes, id: \.self) { text($0).foregroundStyle(.secondary) }
            }
            .purpleBox()
        }
        ForEach(plan.lights) { light in
            HStack(spacing: 8) {
                Group {
                    if let level = light.level, light.isIncluded {
                        NewLightLevel(light: light, level: level, sign: plan.isNew ? nil : "+") { new in tweak { $0.levels[light.id] = new } }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if plan.isNew { text(light.text) } else { line("+", light.text) }
                }
                .purpleBox()
                .opacity(light.isIncluded ? 1 : 0.45)
                if plan.isNew || plan.lights.count > 1 {
                    IncludeSquare(name: light.name, isIncluded: light.isIncluded) { tweak { $0.lights[light.id] = !light.isIncluded } }
                }
            }
        }
        if plan.isNew, !plan.changes.isEmpty {
            VStack(alignment: .leading, spacing: 4) { ForEach(plan.changes) { line("−", removal($0)) } }.purpleBox()
        }
        ForEach(plan.kept) { kept in
            VStack(alignment: .leading, spacing: 1) {
                text(kept.name).fontWeight(.medium)
                text(kept.why).foregroundStyle(.secondary)
            }
            .purpleBox()
        }
    }

    private func removal(_ change: StandardPlan.Change) -> String {
        switch change.kind {
        case .takeOut(let count) where plan.row == .fansOff:
            count == 1 ? String(localized: "Takes 1 fan out of \(change.name)") : String(localized: "Takes \(count) fans out of \(change.name)")
        case .takeOut(1): String(localized: "Takes 1 light out of \(change.name)")
        case .takeOut(let count): String(localized: "Takes \(count) lights out of \(change.name)")
        case .turnOff: String(localized: "Turns off \(change.name), which has nothing left to do")
        case .move, .add, .hours, .time, .edit, .takeShade, .share: change.name
        }
    }

    private var darkText: String? {
        let parts = (plan.new?.conditions ?? []).compactMap { condition -> String? in
            switch condition {
            case .dark(true): String(localized: "after sunset")
            case .reading: AutomationText.condition(condition, vocabulary)
            default: nil
            }
        }
        return parts.isEmpty ? nil : String(localized: "only if \(parts.joined(separator: ", "))")
    }

    private func hourPickers(_ hours: SuggestionHours) -> some View {
        VStack(spacing: 4) {
            DatePicker("From", selection: Binding(get: { hours.from.date }, set: { new in tweak { $0.hours = SuggestionHours(from: TimeOfDay(date: new), to: hours.to) } }),
                       displayedComponents: .hourAndMinute)
            DatePicker("To", selection: Binding(get: { hours.to.date }, set: { new in tweak { $0.hours = SuggestionHours(from: hours.from, to: TimeOfDay(date: new)) } }),
                       displayedComponents: .hourAndMinute)
        }
        .padding(.top, 6)
    }

    private func line(_ mark: String, _ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: mark).fontWeight(.semibold).foregroundStyle(mark == "+" ? Theme.good : .secondary).accessibilityHidden(true)
            text(line)
        }
    }

    private func text(_ line: String) -> Text { Text(line) }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        if isWriting {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel(Text("Saving"))
        } else {
            if !plan.isReady {
                text(whyNotReady)
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }
                VStack(spacing: 8) { actions }
            }
            .padding(.top, 4)
        }
    }

    private var whyNotReady: String {
        if plan.hours?.isValid == false { return String(localized: "The hours need two different times.") }
        if let problem = plan.problem { return problem }
        if plan.row == .darkLights, plan.lux == nil, !plan.tweak.isAfterSunset { return String(localized: "Include After Sunset first.") }
        if plan.row == .matchHours, plan.lights.contains(where: \.isIncluded) { return String(localized: "These are the hours they have now.") }
        if plan.row == .dusk || plan.row == .lightsLeftOn { return String(localized: "Include at least one light.") }
        if plan.row == .startDay || plan.row == .matchHours || plan.row.isWhenOnly { return String(localized: "Include at least one automation.") }
        if plan.row == .matchTemplate { return String(localized: "Include at least one of them.") }
        if plan.row == .moveAccents { return String(localized: "Include at least one light.") }
        if case .moveLights = plan.row { return String(localized: "Include at least one light.") }
        if plan.isBedrooms, plan.row != .darkLights { return String(localized: "Include at least one device.") }
        if plan.isHoursOnly { return String(localized: "These are the hours it has now.") }
        return plan.row == .fansOff ? String(localized: "Include at least one fan.") : plan.isNew ? String(localized: "Include at least one light.") : String(localized: "Include at least one device.")
    }

    @ViewBuilder private var actions: some View {
        PurpleButton(title: Text(plan.makeTitle), isMain: true, isOn: plan.isReady && canWrite, action: make).accessibilityHint("Changes your home")
        PurpleButton(title: Text("Dismiss"), action: dismiss).accessibilityHint("Takes it off this room’s list")
    }
}

/// When it locks up (F3.32, L3): the time as a chip, and under its label whose bedtime it is. Where several
/// bedrooms have one, that's a menu, and what's picked there goes for every lock and garage door's row.
struct LockUpTime: View {
    let plan: StandardPlan
    let tweak: ((inout StandardTweak) -> Void) -> Void

    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    label.fixedSize()
                    Spacer(minLength: 0)
                    chip
                }
                VStack(alignment: .leading, spacing: 6) {
                    label
                    chip
                }
            }
            if isEditing {
                DatePicker("Time", selection: Binding(get: { (plan.time ?? StandardRoom.usualLockUp).date }, set: { new in tweak { $0.time = TimeOfDay(date: new) } }),
                           displayedComponents: .hourAndMinute)
            }
        }
        .purpleBox()
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Time").fontWeight(.medium).accessibilityHidden(true)
            if plan.bedtimes.count > 1 || plan.bedroom == nil && !plan.bedtimes.isEmpty { bedrooms } else if let whose { Text(whose).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// Whose bedtime it is; nil for a time picked by hand, or none yet.
    private var whose: String? { plan.bedroom.map { String(localized: "\($0.whose) bedtime") } }

    /// Which bedroom's it goes by, and the way back to one from a time picked by hand.
    private var bedrooms: some View {
        Menu {
            ForEach(plan.bedtimes) { bedtime in
                Button {
                    withAnimation(.snappy) {
                        isEditing = false
                        StandardSetStore.shared.setLockBedroom(bedtime.id, for: plan.row, in: plan.roomID)
                    }
                } label: {
                    if bedtime.id == plan.bedroom?.id { Label(choice(bedtime), systemImage: "checkmark") } else { Text(choice(bedtime)) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(whose ?? String(localized: "Use a Bedtime"))
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true)
            }
            .font(.footnote)
            .foregroundStyle(Theme.ai)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 28)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityLabel(Text(whose ?? String(localized: "Use a Bedtime")))
        .accessibilityHint("Chooses which bedroom’s bedtime it goes by")
    }

    private func choice(_ bedtime: LockBedtime) -> String { "\(bedtime.name), \(SuggestionText.time(bedtime.time))" }

    private var chip: some View {
        let time = plan.time.map(SuggestionText.time) ?? String(localized: "Choose a Time")
        return PurpleChip(text: time, isEditing: isEditing) {
            withAnimation(.snappy) {
                // What the picker shows is what it is from the start.
                if !isEditing, plan.time == nil { tweak { $0.time = StandardRoom.usualLockUp } }
                isEditing.toggle()
            }
        }
        .accessibilityLabel(plan.time == nil ? Text(time) : Text("Time, \(time)"))
    }
}

/// The line after a change, under the automation it's about (H7): a check and Undo while it's plain;
/// anything else in words, with ×.
struct ChangeLine: View {
    let title: String
    var lines: [String] = []
    var isCareful = false
    var isWriting = false
    var canWrite = true
    var undo: (() -> Void)?
    /// Nil for a plain one, which goes by itself.
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isCareful ? "exclamationmark.triangle.fill" : "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(isCareful ? Theme.warning : Theme.good)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium).foregroundStyle(isCareful ? Theme.warning : Theme.good)
                    ForEach(lines, id: \.self) { Text($0) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            if isWriting {
                ProgressView().frame(minHeight: 44).accessibilityLabel(Text("Saving"))
            } else {
                if let undo {
                    Button(action: undo) {
                        Text("Undo").fontWeight(.semibold).foregroundStyle(canWrite ? Theme.accent : .secondary).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canWrite)
                    .accessibilityHint("Puts your home back as it was")
                }
                if let dismiss {
                    SquircleButton(label: "Dismiss", systemImage: "xmark", look: .tinted(color: .secondary, tint: Theme.off), action: dismiss)
                }
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 4)
        .padding(.vertical, lines.isEmpty ? 0 : 6)
        .frame(minHeight: 44)
    }
}

/// Dismissed Suggestions, from the room's ••• menu: each with Bring Back (H16).
struct DismissedSuggestions: View {
    let roomID: String
    /// Other rooms' locks it shows too, by their own room (F53).
    var sharing: [String: Set<String>] = [:]

    private let standard = StandardSetStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let plans = standard.dismissed(in: roomID, sharing: sharing)
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(plans, id: \.listID) { plan in
                        if plan.listID != plans.first?.listID { Divider().overlay(Theme.rowDivider) }
                        row(plan)
                    }
                }
                .groupCard()
                .padding(16)
            }
            .background(Theme.ground)
            .overlay { if plans.isEmpty { ContentUnavailableView("No Dismissed Suggestions", systemImage: "sparkles") } }
            .navigationTitle("Dismissed Suggestions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } } }
        }
    }

    private func row(_ plan: StandardPlan) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(plan.title).fontWeight(.medium)
                // Which one: a conversion says the same for each.
                Text(plan.changes.first { $0.id == plan.under }?.name ?? plan.group.title).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { withAnimation(.snappy) { standard.bringBack(plan); standard.setDismissed((standard.dismissed[plan.roomID] ?? []).filter { $0.row != plan.row }, in: plan.roomID) } } label: {
                Text("Bring Back").fontWeight(.medium).foregroundStyle(Theme.accent).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Bring Back \(plan.title)"))
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// About Apple's Limit (G10). Apple's page is there to read; it isn't said to state the limit.
struct AppleLimitNote: View {
    static let page = URL(string: "https://developer.apple.com/documentation/homekit/hmactionsettypetriggerowned")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("About Apple’s Limit").font(.headline).accessibilityAddTraits(.isHeader)
            Text("The Home app keeps an automation’s actions inside the automation. Other apps can run them, but can’t change them. They can change scenes.")
            Text("If you leave them there, you can still turn these automations on and off and change their hours here. Change the rest in the Home app.")
            Text("The new scene also shows in the Home app.")
            Link("Apple’s Page on These Actions", destination: Self.page)
                .foregroundStyle(Theme.ai)
                .frame(minHeight: 44)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// For an automation whose actions are the Home app's to change (G9, H11).
struct ChangeInHome: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { openURL(HomeLinks.homeApp) } label: {
            Text("Change in Home").font(.subheadline).foregroundStyle(Theme.accent).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Home app")
    }
}

/// The lock in an open row (G8), with Change in Home for one made there (G9).
struct AutomationLockRow: View {
    let lock: StandardLock
    let isHomeMade: Bool
    let isEnabled: Bool
    let set: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(lock.isLocked ? "Locked" : "Unlocked").fontWeight(.medium)
                Text(why).font(.footnote).foregroundStyle(.secondary)
                if lock.isLocked, isHomeMade {
                    ChangeInHome()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            SquircleButton(label: "Lock", systemImage: lock.isLocked ? "lock.fill" : "lock.open",
                           look: lock.isLocked ? .filled : .tinted(color: .secondary, tint: Theme.off)) { set(!lock.isLocked) }
                .disabled(!canChange || !isEnabled)
                .accessibilityValue(lock.isLocked ? Text("On") : Text("Off"))
                .accessibilityAddTraits(.isToggle)
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    private var canChange: Bool { if case .fixed = lock { false } else { true } }

    private var why: String {
        switch lock {
        case .fixed(let why): why
        case .locked: String(localized: "Suggestions leave it alone.")
        case .unlocked: String(localized: "Suggestions can change it, when you tap one.")
        }
    }
}
