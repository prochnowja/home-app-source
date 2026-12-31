import SwiftData
import SwiftUI

/// A saved automation's Play, Pause and Stop (34, option A1), in its row open or not: three icons
/// side by side in one rounded field, the current one filled (Play green, Pause amber, Stop plain
/// with an ink glyph). While paused, a small amber "Until 7:00 AM" sits right-aligned under the
/// set, which never changes width. Pause opens the three times; tapping the current one does
/// nothing. Each tap writes HomeKit once (`AutomationPause`), and shows its state at once until
/// HomeKit answers, then the automation's own again, so a refused write goes back.
struct AutomationControls: View {
    let automation: RoomAutomation
    let store: any HomeStore
    let existing: RoomLights?
    /// The room's pauses, each automation's own from every room (`RoomLightsEditing.pauses(of:all:)`).
    let pauses: AutomationPauses
    /// Play, Pause or Stop was tapped.
    var changing: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    /// The state just tapped, while HomeKit hasn't answered.
    @State private var pending: AutomationState?

    var body: some View {
        let shown = pending ?? AutomationLogic.state(of: automation, pauses: pauses)
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 2) {
                playButton(shown)
                pauseButton(shown)
                stopButton(shown)
            }
            .padding(3)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .fixedSize()
            // A suggestion's card is writing this one (P4).
            .disabled(suggestions?.isWriting(automation.id) == true)
            if case .paused(let until) = shown {
                // Read with Pause's value instead.
                Text("Until \(until.formatted(date: .omitted, time: .shortened))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .padding(.trailing, 4)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }

    private func playButton(_ shown: AutomationState) -> some View {
        Button {
            guard shown.kind != .play else { return }
            run(.running) { await AutomationPause.play(automation, store: store, existing: existing, context: context) }
        } label: {
            AutomationStateFace(kind: .play, isSelected: shown.kind == .play)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Play"))
        .accessibilityAddTraits(shown.kind == .play ? .isSelected : [])
    }

    @ViewBuilder private func pauseButton(_ shown: AutomationState) -> some View {
        if case .paused(let until) = shown {
            // The current state: a tap does nothing.
            Button {} label: { AutomationStateFace(kind: .pause, isSelected: true) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Pause"))
                .accessibilityValue(Text("until \(until.formatted(date: .omitted, time: .shortened))"))
                .accessibilityAddTraits(.isSelected)
        } else {
            Menu {
                Section("Pause") {
                    PauseChoices { choice in
                        run(.paused(until: AutomationLogic.pauseEnd(choice, now: .now))) {
                            await AutomationPause.pause(automation, choice, store: store, existing: existing, context: context)
                        }
                    }
                }
            } label: {
                AutomationStateFace(kind: .pause, isSelected: false)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Pause"))
        }
    }

    private func stopButton(_ shown: AutomationState) -> some View {
        Button {
            guard shown.kind != .stop else { return }
            run(.stopped) { await AutomationPause.stop(automation, store: store, existing: existing, context: context) }
        } label: {
            AutomationStateFace(kind: .stop, isSelected: shown.kind == .stop)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Stop"))
        .accessibilityAddTraits(shown.kind == .stop ? .isSelected : [])
    }

    /// Shows `target` until the write finishes, then the automation's own state again. Ignored
    /// while a write runs.
    private func run(_ target: AutomationState, _ write: @escaping @MainActor () async -> Void) {
        guard pending == nil else { return }
        pending = target
        changing()
        Task {
            await write()
            pending = nil
        }
    }
}

extension AutomationState.Kind {
    var symbol: String {
        switch self {
        case .play: "play.fill"
        case .pause: "pause.fill"
        case .stop: "stop.fill"
        }
    }

    /// The glyph's color when it's the current one: Budget's funded green, needs-money amber, ink.
    var ink: Color {
        switch self {
        case .play: Theme.good
        case .pause: Theme.warning
        case .stop: Color.primary
        }
    }

    var fill: Color {
        switch self {
        case .play: Theme.goodBackground
        case .pause: Theme.warningBackground
        case .stop: Theme.surface
        }
    }
}

/// The open row's icon (34): a second tap (the first opened the row) opens the icon picker. Ringed
/// in the accent with a small pencil badge, so it reads as changeable.
struct AutomationIconButton: View {
    let automation: RoomAutomation
    /// What it's for in its room, whose icon is its default (F3g, S11).
    let part: RoomPart?
    let active: Bool

    @State private var showsPicker = AutomationIconButton.opensAtLaunch
    private let icons = AutomationIcons.shared

    var body: some View {
        let symbol = icons.symbol(for: automation, part: part), color = part?.color ?? .standard
        Button { showsPicker = true } label: {
            IconSquare(systemImage: symbol, color: color.color, tint: color.tint, active: active, size: 32)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.accent, lineWidth: 2)
                        .padding(-2)
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(Theme.accent, in: Circle())
                        .overlay { Circle().strokeBorder(Theme.selection, lineWidth: 2) }
                        .offset(x: 6, y: 6)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Change Icon"))
        .accessibilityValue(Text(AutomationIcons.label(symbol)))
        .popover(isPresented: $showsPicker) {
            AutomationIconPicker(automation: automation, part: part) { showsPicker = false }
                .popoverContent(width: 318, padding: 14, fitsHeight: false)
        }
    }

    /// `-sampleAutomationIcon` with `-sampleHome` (Debug): the open row's icon picker opens with
    /// the room, for screenshots (with `-sampleDraft edit`).
    private static var opensAtLaunch: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains("-sampleAutomationIcon")
        #else
        false
        #endif
    }
}

/// The icon picker (34): "Icon", the symbols in three groups, the current one ringed in the
/// accent, and Use Default (its part's icon, or its kind's). A pick closes it.
struct AutomationIconPicker: View {
    let automation: RoomAutomation
    let part: RoomPart?
    let done: () -> Void

    private let icons = AutomationIcons.shared
    @ScaledMetric(relativeTo: .title3) private var cell = 42.0
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    var body: some View {
        let current = icons.symbol(for: automation, part: part)
        let fallback = AutomationIcons.defaultSymbol(for: automation, part: part)
        VStack(alignment: .leading, spacing: 8) {
            Text("Icon")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AutomationIcons.groups, id: \.title) { group in
                        Text(group.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(group.symbols, id: \.self) { symbol in
                                symbolButton(symbol, selected: symbol == current)
                            }
                        }
                    }
                    Button {
                        icons.set(nil, for: automation.id)
                        done()
                    } label: {
                        Label("Use Default", systemImage: fallback)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(Theme.off, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .accessibilityAddTraits(icons.chosen(for: automation.id) == nil ? .isSelected : [])
                }
                // Room for the current icon's 2pt ring at the edges.
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 460)
        }
    }

    private func symbolButton(_ symbol: String, selected: Bool) -> some View {
        Button {
            icons.set(symbol, for: automation.id)
            done()
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(selected ? Theme.accent : Color.primary)
                .frame(maxWidth: .infinity, minHeight: cell)
                .background(selected ? Theme.selection : Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(AutomationIcons.label(symbol)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One of Play, Pause and Stop: its glyph in tertiary gray, or filled in its colors when it's the
/// current one. A break in a bedroom's day has the same ones (F3f).
struct AutomationStateFace: View {
    let kind: AutomationState.Kind
    let isSelected: Bool

    @ScaledMetric(relativeTo: .footnote) private var width = 32.0
    @ScaledMetric(relativeTo: .footnote) private var height = 30.0

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.footnote.weight(.bold))
            .foregroundStyle(isSelected ? kind.ink : Color(uiColor: .tertiaryLabel))
            .frame(width: width, height: height)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(kind.fill)
                        .shadow(color: .black.opacity(kind == .stop ? 0.08 : 0), radius: 1, y: 1)
                }
            }
            .contentShape(.rect)
    }
}
