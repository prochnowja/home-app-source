import SwiftUI

// W1 - Whole-House Suggestion Queue: Suggest Changes' page for the whole house, from Rooms' •••
// menu. It only shows the run, which `SuggestionHouse` keeps going when this is closed (Q3).

struct SuggestionHousePage: View {
    let place: SuggestionPage.Place
    let close: () -> Void

    @Environment(SuggestionHouse.self) private var house: SuggestionHouse?
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.openSuggestion) private var openSuggestion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SuggestionPageHeader(subject: String(localized: "Whole House")) {
                Button("Done", action: close)
                    .font(.body.weight(.semibold))
            }
            if let house {
                status(house)
                SuggestionPageScroll(place: place) { rooms(house) }
            }
        }
        // Awake while this shows a run that's going, and only then (Q7).
        .onAppear { house?.pageAppeared() }
        .onDisappear { house?.pageDisappeared() }
    }

    // MARK: How it's going

    @ViewBuilder private func status(_ house: SuggestionHouse) -> some View {
        switch house.phase {
        case .idle:
            SuggestionNote(Text("Suggest Changes is running for a room or a light. Open this again when it’s done."))
        case .reading:
            row { SuggestionWorkingLine(text: Text("Reading usage…")) } action: { stop(house) }
        case .checking(let room, let number, let count):
            row { SuggestionWorkingLine(text: Text("Checking \(room), \(number) of \(count)"), detail: light(house)) } action: { stop(house) }
        case .finished:
            row { headline(house.summary(suggestions)) } action: { again(house) }
        case .stopped:
            row { headline(String(localized: "Stopped")) } action: { again(house) }
        case .unavailable(let why):
            row { SuggestionNote(Text(verbatim: why)) } action: { again(house) }
        case .noUsage(let reason):
            row { SuggestionNote(Text(reason.text)) } action: { again(house) }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            action()
                .font(.subheadline)
                .tint(Theme.accent)
                .frame(minHeight: 44)
        }
    }

    private func headline(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stop(_ house: SuggestionHouse) -> some View {
        Button("Stop") { house.stop() }
            .accessibilityHint("Finished rooms keep their suggestions")
    }

    private func again(_ house: SuggestionHouse) -> some View {
        Button("Run Again") { house.runAgain() }
            .disabled(house.hasOwnRun)
    }

    private func light(_ house: SuggestionHouse) -> Text? {
        guard case .asking(let light, let number, let count) = house.current?.phase else { return nil }
        return Text("\(light), \(number) of \(count)")
    }

    // MARK: The rooms

    @ViewBuilder private func rooms(_ house: SuggestionHouse) -> some View {
        ForEach(house.rooms.filter { $0.state == .checked }) { room in
            if let runner = room.runner {
                VStack(alignment: .leading, spacing: 6) {
                    heading(Text(verbatim: room.name))
                    SuggestionFindings(runner: runner, results: SuggestionHouse.waiting(runner, suggestions), open: open, openRow: openRow)
                }
            }
        }
        lines(house.rooms.filter { $0.state == .waiting }) { _ in String(localized: "Waiting") }
        lines(house.rooms.filter { $0.state == .notChecked }) { _ in String(localized: "Not checked") }
        let skipped = house.rooms.filter { if case .skipped = $0.state { true } else { false } }
        if !skipped.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                heading(Text("Not Checked"))
                lines(skipped) { if case .skipped(let why) = $0.state { why } else { "" } }
            }
        }
        if !house.isRunning, !house.rooms.isEmpty {
            SuggestionModelRow(line: house.modelLine, copyText: house.copyText, usedEditedPrompt: house.usedEditedPrompt)
        }
    }

    private func heading(_ text: Text) -> some View {
        text.font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 4)
    }

    /// One compact line for each room that has nothing to show.
    @ViewBuilder private func lines(_ rooms: [SuggestionHouse.Room], detail: @escaping (SuggestionHouse.Room) -> String) -> some View {
        if !rooms.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rooms) { room in
                    let name = Text(verbatim: room.name).font(.subheadline)
                    let detail = Text(verbatim: detail(room)).font(.footnote).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            name
                            Spacer(minLength: 8)
                            detail
                        }
                        VStack(alignment: .leading, spacing: 1) { name; detail }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// Closes the page and goes to the card (Q17); the run goes on.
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
