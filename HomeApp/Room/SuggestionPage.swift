import SwiftUI
import UIKit

// P4 - Suggest Changes: the page that runs it, in a light's
// popover, on its page in Home Usage, or over a room for all its lights. Opening it is the tap that
// starts the run; Cancel, or closing it, stops the run with nothing kept (S2).

/// Shows a suggestion's card in its room's Automations list (S13), wherever it was tapped.
struct OpenSuggestion: Sendable {
    var open: @MainActor @Sendable (Suggestion) -> Void
    /// The same for a row about a room's fans (W3, K17).
    var openRow: @MainActor @Sendable (StandardPlan) -> Void = { _ in }
    /// A room at the first of those waiting there, by its ID and name (F43, C4).
    var openFirst: @MainActor @Sendable (_ id: String, _ name: String) -> Void = { _, _ in }

    /// `go` closes what it was tapped in and shows the room, by its ID and name; `show` opens the
    /// card or row there.
    init(_ suggestions: SuggestionStore?, go: @escaping @MainActor @Sendable (_ id: String, _ name: String, _ show: () -> Void) -> Void) {
        open = { suggestion in go(suggestion.roomID, suggestion.room) { suggestions?.show(suggestion.id) } }
        openRow = { plan in
            go(plan.roomID, plan.roomName) {
                suggestions?.opened = nil
                StandardSetStore.shared.show(plan.row, in: plan.roomID)
            }
        }
        openFirst = { id, name in
            go(id, name) {
                suggestions?.opened = nil
                StandardSetStore.shared.showFirst(in: id)
            }
        }
    }

    init(open: @escaping @MainActor @Sendable (Suggestion) -> Void) { self.open = open }
}

extension EnvironmentValues {
    @Entry var openSuggestion: OpenSuggestion? = nil
}

struct SuggestionPage: View {
    enum Place { case popover, sheet }

    let request: SuggestionRequest
    let place: Place
    let close: () -> Void

    @Environment(UsageLibrary.self) private var library: UsageLibrary?
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.openSuggestion) private var openSuggestion
    @Environment(\.dismiss) private var dismiss
    @State private var runner = SuggestionRunner()
    @Environment(SuggestionHouse.self) private var house: SuggestionHouse?
    /// The whole house was being checked when this opened, so it didn't start (W1, Q6).
    @State private var isBlocked = false
    @State private var showsHouse = false

    private var isRunning: Bool {
        if isBlocked { return false }
        return switch runner.phase {
        case .reading, .asking: true
        case .finished, .unavailable, .noUsage, .stopped: false
        }
    }

    private var subject: String { request.isRoom ? request.room.name : "\(request.lights.first?.name ?? ""), \(request.room.name)" }

    var body: some View {
        Group {
            if showsHouse {
                SuggestionHousePage(place: place, close: close)
            } else {
                page
            }
        }
        .task {
            guard let suggestions, !isBlocked else { return }
            guard let house else { return await run(suggestions) }
            isBlocked = !(await house.ownRun { await run(suggestions) })
        }
    }

    private func run(_ suggestions: SuggestionStore) async {
        await runner.run(request, library: library, suggestions: suggestions, writer: suggestions.makeWriter(), choice: AutomationSettings.choice())
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 12) {
            SuggestionPageHeader(subject: subject) {
                Button(isRunning ? "Cancel" : "Done", action: close)
                    .font(.body.weight(isRunning ? .regular : .semibold))
            }
            SuggestionPageScroll(place: place) {
                if isBlocked {
                    blocked
                } else {
                    sources
                    outcome
                }
            }
        }
    }

    @ViewBuilder private var blocked: some View {
        SuggestionNote(house?.isRunning == true ? Text("The whole house is being checked, and only one run goes at a time.")
            : Text("The whole house has just been checked. Open this again to run it."))
        Button("Show Whole House") { showsHouse = true }
            .font(.subheadline)
            .tint(Theme.accent)
            .frame(minHeight: 44)
    }

    // MARK: What it read (S3)

    @ViewBuilder private var sources: some View {
        if let usage = runner.sources.usage { read(usage) }
        if let home = runner.sources.home { read(home) }
        ForEach(runner.sources.unread, id: \.self) { name in
            CheckLine(symbol: "exclamationmark.triangle.fill", label: String(localized: "Couldn’t Be Read"), color: Theme.warning, text: name)
        }
    }

    private func read(_ text: String) -> some View {
        CheckLine(symbol: "checkmark.circle.fill", label: String(localized: "Read"), color: Theme.good, text: text)
    }

    @ViewBuilder private var outcome: some View {
        switch runner.phase {
        case .reading:
            SuggestionWorkingLine(text: Text("Reading usage…"))
        case .asking(let light, let number, let count):
            SuggestionWorkingLine(text: request.isRoom ? Text("\(light), \(number) of \(count)") : Text("Looking for changes…"))
        case .stopped:
            SuggestionNote(Text("Stopped. Nothing was kept."))
        case .unavailable, .noUsage, .finished:
            // As each is now: its card may have been tweaked since.
            let results = runner.results.map { suggestions?[$0.id] ?? $0 }, shown = results.filter { suggestions?.isCovered($0) != true }
            SuggestionFindings(runner: runner, results: shown, covered: results.count - shown.count, open: open, openRow: openRow)
            if runner.phase == .finished, runner.modelLine != nil || runner.copyText != nil {
                SuggestionModelRow(line: runner.modelLine, copyText: runner.copyText, usedEditedPrompt: runner.usedEditedPrompt)
            }
        }
    }

    private func open(_ suggestion: Suggestion) {
        guard let openSuggestion else { return }
        dismiss()
        openSuggestion.open(suggestion)
    }

    private func openRow(_ plan: StandardPlan) {
        guard let openSuggestion else { return }
        dismiss()
        openSuggestion.openRow(plan)
    }
}

// MARK: The page's parts, for a room's or light's run and the whole house's (W1, Q14)

struct SuggestionPageHeader<Actions: View>: View {
    let subject: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Suggest Changes")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(subject)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
                .tint(Theme.accent)
                .frame(minHeight: 44)
        }
    }
}

struct SuggestionPageScroll<Content: View>: View {
    let place: SuggestionPage.Place
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: place == .popover ? 420 : .infinity)
    }
}

struct SuggestionWorkingLine: View {
    let text: Text
    var detail: Text?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .symbolEffect(.pulse)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                text.font(.subheadline.weight(.medium))
                detail?.font(.footnote).foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 8)
            ProgressView()
        }
        .foregroundStyle(Theme.ai)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct SuggestionNote: View {
    let text: Text

    init(_ text: Text) { self.text = text }

    var body: some View {
        text.font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a run came to: its suggestions, or why there are none.
struct SuggestionFindings: View {
    let runner: SuggestionRunner
    /// Its suggestions as they are now.
    let results: [Suggestion]
    /// How many the room's rows do already, which can't be opened (W2a, H9).
    var covered = 0
    let open: (Suggestion) -> Void
    var openRow: (StandardPlan) -> Void = { _ in }

    /// The rows about its fans, as they are now (W3, K17).
    private var rows: [StandardPlan] { SuggestionHouse.waitingRows(runner) }

    /// Why some fans have none, each reason once with the fans it's for (K6, K21).
    private var fanReasons: [(why: String, names: [String])] {
        runner.fans.reduce(into: []) { reasons, fan in
            guard let why = fan.why, !fan.isQuiet else { return }
            if let index = reasons.firstIndex(where: { $0.why == why }) { reasons[index].names.append(fan.name) } else { reasons.append((why, [fan.name])) }
        }
    }

    var body: some View {
        switch runner.phase {
        case .reading, .asking, .stopped: EmptyView()
        case .unavailable(let why): SuggestionNote(Text(verbatim: why))
        case .noUsage(let reason): SuggestionNote(Text(reason.text))
        case .finished:
            let rows = rows
            if runner.results.isEmpty, runner.rows.isEmpty {
                if let why = runner.notWorth {
                    SuggestionNote(Text(verbatim: why))
                } else if runner.hasLooked, runner.causes.isEmpty { SuggestionNote(Text("Nothing to change.")) }
            } else if results.isEmpty, rows.isEmpty {
                if covered == 0 { SuggestionNote(Text("No suggestions left.")) }
            } else {
                VStack(spacing: 0) {
                    ForEach(results) { suggestion in
                        if suggestion.id != results.first?.id { Divider().overlay(Theme.rowDivider) }
                        SuggestionResultRow(suggestion: suggestion, detail: suggestion.subtitle) { open(suggestion) }
                    }
                    ForEach(rows) { plan in
                        if !results.isEmpty || plan.row != rows.first?.row { Divider().overlay(Theme.rowDivider) }
                        SuggestionResultRow(plan: plan, detail: plan.subtitle) { openRow(plan) }
                    }
                }
            }
            if covered > 0 {
                SuggestionNote(covered == 1 ? Text("1 suggestion is left out: the room’s automations, or a row there, cover it.")
                    : Text("\(covered) suggestions are left out: the room’s automations, or a row there, cover them."))
            }
            // What the app found, where the answer had nothing that would help (R12).
            ForEach(runner.causes, id: \.self) { cause in SuggestionNote(Text("\(cause) No change passed the checks.")) }
            ForEach(runner.failures) { failure in
                CheckLine(symbol: "exclamationmark.triangle.fill", label: failure.light, color: Theme.warning, text: failure.why)
            }
            ForEach(fanReasons, id: \.why) { reason in
                CheckLine(symbol: "exclamationmark.triangle.fill", label: SuggestionText.list(reason.names), color: Theme.warning, text: reason.why)
            }
            if !runner.skipped.isEmpty {
                Text("Hardly on in the empty room: \(SuggestionText.list(runner.skipped))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            let quiet = runner.fans.filter(\.isQuiet).map(\.name)
            if !quiet.isEmpty {
                Text("Not left on enough to suggest anything: \(SuggestionText.list(quiet))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The model that answered, with Copy.
struct SuggestionModelRow: View {
    let line: String?
    let copyText: String?
    let usedEditedPrompt: Bool

    var body: some View {
        HStack {
            if let line { ModelBadge(text: line) }
            Spacer(minLength: 8)
            if let copyText {
                Button("Copy") { UIPasteboard.general.string = copyText }
                    .font(.subheadline)
                    .tint(Theme.accent)
                    .frame(minHeight: 44)
                    .accessibilityHint("Copies the checks, the facts, the answer and what was dropped")
            }
        }
        if usedEditedPrompt {
            Text("With your edited prompt")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Suggest Changes over a whole screen.
    func suggestionSheet() -> some View {
        padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.surface)
            .presentationDetents([.medium, .large])
    }
}

/// A suggestion as a row: on the page, and in Home Usage.
struct SuggestionResultRow: View {
    let title: String
    let symbol: String
    let color: Color
    let tint: Color
    let detail: String
    let action: () -> Void

    init(suggestion: Suggestion, detail: String, action: @escaping () -> Void) {
        (title, symbol, color, tint) = (suggestion.withShownNames.title, suggestion.kind.symbol, suggestion.kind.color, suggestion.kind.tint)
        (self.detail, self.action) = (detail, action)
    }

    /// A row about a room's fans (W3, K17).
    init(plan: StandardPlan, detail: String, action: @escaping () -> Void) {
        (title, symbol, color, tint) = (plan.title, "fan.fill", Theme.air, Theme.airTint)
        (self.detail, self.action) = (detail, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconSquare(systemImage: symbol, color: color, tint: tint, active: true, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows it in the room’s automations")
    }
}

extension Suggestion.Kind {
    var symbol: String {
        switch self {
        case .light: "lightbulb.fill"
        case .hours: "clock.fill"
        case .scene: "square.stack.fill"
        }
    }

    var color: Color { self == .light ? Theme.light : Theme.accent }
    var tint: Color { self == .light ? Theme.lightTint : Theme.selection }
}

/// How many suggestions wait in a room (S13; F43): beside Occupied on its card, only while there are some.
struct RoomSuggestionsButton: View {
    let roomID: String
    let roomName: String
    /// Other rooms' locks it shows too, by their own room (F53).
    var sharing: [String: Set<String>] = [:]

    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.openSuggestion) private var openSuggestion

    /// The rows its list shows, and what Suggest Changes found that's still open there (C1).
    static func count(in roomID: String, sharing: [String: Set<String>] = [:], _ suggestions: SuggestionStore?) -> Int {
        StandardSetStore.shared.count(in: roomID, sharing: sharing) + (suggestions?.waiting(in: roomID).count ?? 0)
    }

    var body: some View {
        let total = Self.count(in: roomID, sharing: sharing, suggestions)
        if total > 0, let openSuggestion {
            Button { openSuggestion.openFirst(roomID, roomName) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text(total, format: .number).monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.ai)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Theme.aiTint, in: .capsule)
                .fixedSize()
                .frame(minWidth: 44, minHeight: 24, alignment: .leading)
                // Taller to the touch than it looks, so the card keeps its height.
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(total == 1 ? Text("1 suggestion") : Text("\(total) suggestions"))
            .accessibilityHint("Opens the room at the first one")
        }
    }
}
