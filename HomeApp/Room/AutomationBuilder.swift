import Foundation
import Observation
import SwiftData
import SwiftUI

/// The Automations column's state (12, 30): the request, Build and Stop, the draft open in the
/// list (a new one, or an automation opened from it), its summary, and Save Off / Turn On.
/// Nothing reaches HomeKit except through `save`, which only the two buttons call (A7).
@Observable
final class AutomationBuilder {
    enum Phase: Equatable {
        case idle, building, draft
    }

    struct Summary: Equatable {
        var text: String
        /// The description it was written from.
        var fingerprint: String
    }

    var prompt = ""
    private(set) var phase: Phase = .idle
    /// The draft the card shows; the card's chips change it.
    var draft: AutomationDraft?
    /// "On Device · 1.4 s", after Build.
    private(set) var modelLine: String?
    /// Why there's no draft: the model can't answer, or building failed.
    private(set) var notice: String?
    private(set) var summary: Summary?
    private(set) var summarizing = false
    private(set) var saving = false
    /// What a remote's ••• asked for (27), until the Automations list takes it: it asks first
    /// before anything unsaved is lost.
    var request: AutomationRequest?
    /// Where the timeline was held for this draft, or for the one that's being built, which stands there
    /// rather than at the end of the list (F3.29, T11). Nil for any other.
    private(set) var held: AutomationDraft.Start?
    /// What HomeKit said when a save didn't go through.
    private(set) var saveFailure: String?

    /// The automation opened from the list, and its description then: while the draft still reads
    /// the same, a summary written for it is stored at once, so the card and the list agree (M4).
    @ObservationIgnored private var opened: (triggerID: String, description: String)?
    /// The opened automation's draft as read from HomeKit, to tell whether it has been changed.
    @ObservationIgnored private var openedDraft: AutomationDraft?
    @ObservationIgnored let writer: any AutomationWriter
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var summaryTask: Task<Void, Never>?

    init(writer: any AutomationWriter) {
        self.writer = writer
    }

    var isEditingExisting: Bool { draft?.triggerID != nil }

    /// Whether closing the open row would lose something (30): a new draft (from Build or blank),
    /// or an opened automation that has been changed. Then the list asks before it closes.
    var hasUnsavedWork: Bool {
        guard let draft else { return false }
        return draft.triggerID == nil || draft != openedDraft
    }

    /// Build needs a request, and no draft open: Discard or save it first.
    var canBuild: Bool {
        draft == nil && phase != .building && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The sparkle with an empty request opens a blank draft (30, A5), under the same lock as Build.
    var canStartBlank: Bool {
        draft == nil && phase != .building && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A blank automation (30, A5): no When, Only If or Do yet, open at the end of the list.
    func startBlank() {
        guard canStartBlank else { return }
        clear()
        draft = .blank()
        phase = .draft
    }

    /// A blank one with its When filled in, from a hold on the timeline (F3.29, T11).
    func startBlank(at start: AutomationDraft.Start) {
        guard draft == nil, phase != .building else { return }
        clear()
        var blank = AutomationDraft.blank()
        blank.start = start
        (draft, held, phase) = (blank, start, .draft)
    }

    // MARK: Build

    /// Asks the model for a draft from the request, with the room's summary. An unavailable model
    /// or a failed answer leaves a line instead of a draft. `held`: the start picked on the timeline,
    /// which it keeps unless the request names another (F3.29, T11).
    func build(vocabulary: AutomationVocabulary, automations: [RoomAutomation], choice: AutomationModelChoice, at held: AutomationDraft.Start? = nil) {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canBuild else { return }
        clear()
        let route: ModelRoute
        switch ModelRoute.plan(choice, state: writer.state) {
        case .success(let planned): route = planned
        case .failure(let unavailable):
            notice = unavailable.reason
            return
        }
        // Nothing for an automation to set: the model would have no device to choose (m3).
        guard !vocabulary.offered.isEmpty else {
            notice = String(localized: "The \(vocabulary.roomName) has nothing an automation can set.")
            return
        }
        phase = .building
        self.held = held
        let asked = held.map { AutomationPrompt.request(request, at: $0, vocabulary) } ?? request
        let writer = writer
        buildTask = Task {
            let clock = ContinuousClock()
            let started = clock.now
            do {
                var route = route
                var draft: AutomationDraft
                do {
                    draft = try await writer.draft(for: asked, vocabulary: vocabulary, automations: automations, choice: route.choice)
                } catch where !(error is CancellationError) && !Task.isCancelled {
                    // Private Cloud couldn't answer (no network, say): try on device once.
                    guard let fallback = route.fallback(after: error, state: writer.state) else { throw error }
                    Log.debug("automation build fell back to on device: \(type(of: error))")
                    route = fallback
                    draft = try await writer.draft(for: asked, vocabulary: vocabulary, automations: automations, choice: route.choice)
                }
                guard !Task.isCancelled else { return }
                let elapsed = started.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                if let held { draft = AutomationPrompt.keeping(held, in: draft, words: request) }
                self.draft = draft
                modelLine = route.line(seconds: seconds)
                phase = .draft
                refreshSummary(vocabulary: vocabulary, choice: choice, waits: false)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                Log.debug("automation build failed: \(type(of: error))")
                notice = String(localized: "Couldn't build it. Try saying it another way.")
                self.held = nil
                phase = .idle
            }
        }
    }

    /// Stop, while building.
    func stop() {
        buildTask?.cancel()
        buildTask = nil
        held = nil
        phase = .idle
    }

    /// An automation from the list, read from HomeKit, with its stored summary if it's current.
    func open(_ automation: RoomAutomation, stored: AutomationSummary?, vocabulary: AutomationVocabulary,
              choice: AutomationModelChoice, context: ModelContext? = nil) {
        guard let draft = automation.draft else { return }
        clear()
        self.draft = draft
        openedDraft = draft
        phase = .draft
        let description = AutomationText.describe(draft, in: vocabulary)
        opened = (automation.id, description)
        if let stored, let text = SummaryRule.shown(text: stored.text, storedFingerprint: stored.fingerprint, description: description) {
            summary = Summary(text: text, fingerprint: description)
        } else {
            refreshSummary(vocabulary: vocabulary, choice: choice, waits: false, context: context)
        }
    }

    /// The opened automation with a suggestion's change filled in (P4, T2), not saved: closing it
    /// asks first, as for any other change.
    func fill(_ changed: AutomationDraft) {
        guard phase == .draft, let id = draft?.triggerID, changed.triggerID == id else { return }
        draft = changed
    }

    /// A draft as if built, without a model: a suggested new automation (P4, T2), and the sample
    /// home's `-sampleDraft`.
    func show(_ draft: AutomationDraft, prompt: String, modelLine: String?) {
        clear()
        self.prompt = prompt
        self.draft = draft
        self.modelLine = modelLine
        phase = .draft
    }

    /// Discard, Cancel Changes, collapsing the open row, or after saving: back to an empty builder
    /// (the request stays to try again).
    func discard() {
        clear()
    }

    private func clear() {
        buildTask?.cancel()
        summaryTask?.cancel()
        buildTask = nil
        summaryTask = nil
        draft = nil
        held = nil
        opened = nil
        openedDraft = nil
        modelLine = nil
        notice = nil
        summary = nil
        summarizing = false
        saveFailure = nil
        phase = .idle
    }

    // MARK: Summary (A8)

    /// Writes the summary again if the draft changed since it was written, or on Regenerate.
    /// After a chip edit it waits a moment, so a run of edits writes it once. For an automation
    /// opened from the list and not changed, the new sentence is stored at once with `context`
    /// (a local write only; HomeKit isn't touched), so the list shows it too.
    func refreshSummary(vocabulary: AutomationVocabulary, choice: AutomationModelChoice, regenerate: Bool = false, waits: Bool = true,
                        context: ModelContext? = nil) {
        // A blank draft says nothing yet: no sentence until it has a When (30).
        guard let draft, !draft.hasNoStart else { return }
        let description = AutomationText.describe(draft, in: vocabulary)
        guard SummaryRule.needsWriting(storedFingerprint: summary?.fingerprint, description: description, regenerate: regenerate) else { return }
        summaryTask?.cancel()
        guard case .success(let route) = ModelRoute.plan(choice, state: writer.state) else {
            summarizing = false
            return
        }
        summarizing = true
        let writer = writer
        summaryTask = Task {
            if waits { try? await Task.sleep(for: .milliseconds(800)) }
            guard !Task.isCancelled else { return }
            var text: String?
            do {
                text = try await writer.summary(of: description, choice: route.choice)
            } catch where !(error is CancellationError) && !Task.isCancelled {
                if let fallback = route.fallback(after: error, state: writer.state) {
                    text = try? await writer.summary(of: description, choice: fallback.choice)
                }
            } catch {
                text = nil
            }
            guard !Task.isCancelled else { return }
            if let text, !text.isEmpty {
                summary = Summary(text: text, fingerprint: description)
                if let context, let opened, opened.description == description, self.draft?.triggerID == opened.triggerID {
                    AutomationSummaries.store(text, fingerprint: description, for: opened.triggerID, in: context)
                }
            }
            summarizing = false
        }
    }

    /// The summary, while it still describes the draft.
    func currentSummary(vocabulary: AutomationVocabulary) -> String? {
        guard let draft, let summary else { return nil }
        return SummaryRule.shown(text: summary.text, storedFingerprint: summary.fingerprint,
                                 description: AutomationText.describe(draft, in: vocabulary))
    }

    // MARK: Save (A7, A8)

    /// Which save buttons the card shows: a new draft gets Save Off and Turn On;
    /// an opened automation gets one Save that keeps it on or off as it is now in HomeKit.
    enum SaveButtons: Equatable {
        case saveOffOrTurnOn
        case save(keepsOn: Bool)

        static func `for`(_ draft: AutomationDraft?, automations: [RoomAutomation]) -> SaveButtons {
            guard let triggerID = draft?.triggerID else { return .saveOffOrTurnOn }
            return .save(keepsOn: automations.first { $0.id == triggerID }?.isEnabled ?? false)
        }
    }


    /// Save Off (`enable` false) or Turn On. Writes to HomeKit through the store, then stores the
    /// summary for what was saved: the card's if it's current, else written once now.
    /// `suggestions`: a suggestion's card and the editor don't write at the same time (P4, T4).
    func save(enable: Bool, store: any HomeStore, vocabulary: AutomationVocabulary, choice: AutomationModelChoice,
              context: ModelContext, suggestions: SuggestionStore? = nil) async {
        guard let draft, !saving, suggestions?.beginEditorSave() ?? true else { return }
        saving = true
        saveFailure = nil
        defer {
            saving = false
            suggestions?.endEditorSave()
        }
        func reading() -> SuggestionReading? {
            store.homeAutomations()?.automations.first { $0.id == draft.triggerID }.map { SuggestionReading($0) }
        }
        let before = reading()
        switch await store.saveAutomation(draft, enable: enable) {
        case .failed(let message):
            saveFailure = message
        case .refused(let message):
            // Said only when the home reads as it did.
            saveFailure = message + " " + (before != nil && reading() == before ? AutomationSaveText.nothingChanged
                : String(localized: "Check this automation in the Home app."))
        case .partly(let message, let actionSetID):
            saveFailure = message
            // The automation keeps a set this app made, so it's recorded as after a save.
            if let actionSetID, let triggerID = draft.triggerID {
                AutomationSummaries.store(nil, fingerprint: nil, actionSetID: actionSetID, for: triggerID, in: context)
            }
        case .saved(let triggerID, let actionSetID):
            let description = AutomationText.describe(draft, in: vocabulary)
            var text = summary?.fingerprint == description ? summary?.text : nil
            if text == nil, writer.state(choice) == .available {
                text = try? await writer.summary(of: description, choice: choice)
            }
            if let text, !text.isEmpty {
                AutomationSummaries.store(text, fingerprint: description, actionSetID: actionSetID, for: triggerID, in: context)
            } else if let actionSetID {
                // No sentence yet (the list writes one later), but the set it made is recorded now.
                AutomationSummaries.store(nil, fingerprint: nil, actionSetID: actionSetID, for: triggerID, in: context)
            }
            clear()
        }
    }
}

/// The stored summaries (SchemaV7): saved with the automation, and written again only when an
/// automation's description no longer matches the one its summary was written from (it was
/// changed, here or in the Home app).
enum AutomationSummaries {
    /// Upserts the automation's row: a new sentence (with the description it was written from)
    /// when given, and the action set the app made for it when given. Nil leaves that part as is.
    static func store(_ text: String?, fingerprint: String?, actionSetID: String? = nil, for triggerID: String,
                      in context: ModelContext) {
        let existing = try? context.fetch(FetchDescriptor<AutomationSummary>(predicate: #Predicate { $0.triggerID == triggerID }))
        let summary = existing?.first ?? {
            let new = AutomationSummary(triggerID: triggerID, text: "", fingerprint: "", written: .distantPast)
            context.insert(new)
            return new
        }()
        if let text, let fingerprint {
            summary.text = text
            summary.fingerprint = fingerprint
            summary.written = .now
        }
        if let actionSetID { summary.actionSetID = actionSetID }
        do {
            try context.save()
        } catch {
            Log.debug("summary not saved: \(error.localizedDescription)")
        }
    }

    /// Writes a summary for each of the room's automations that has none for what it does now,
    /// one at a time, while the room is open. Nothing if the model isn't available.
    static func refresh(_ automations: [RoomAutomation], stored: [AutomationSummary], vocabulary: AutomationVocabulary,
                        writer: any AutomationWriter, choice: AutomationModelChoice, context: ModelContext) async {
        guard writer.state(choice) == .available else { return }
        let byID = Dictionary(stored.map { ($0.triggerID, $0) }, uniquingKeysWith: { first, _ in first })
        for automation in automations {
            guard let draft = automation.draft, !Task.isCancelled else { continue }
            let description = AutomationText.describe(draft, in: vocabulary)
            guard SummaryRule.needsWriting(storedFingerprint: byID[automation.id]?.fingerprint, description: description) else { continue }
            guard let text = try? await writer.summary(of: description, choice: choice), !text.isEmpty, !Task.isCancelled else { continue }
            store(text, fingerprint: description, for: automation.id, in: context)
        }
    }
}

/// Hands the recorded action sets to the live home, so it knows which sets are its own (M1/M2)
/// and leaves them out of the scene lists (m1).
struct OwnedActionSetsSync: View {
    let home: HomeKitStore
    @Query private var records: [AutomationSummary]

    var body: some View {
        Color.clear
            .onChange(of: Dictionary(records.filter { !$0.actionSetID.isEmpty }.map { ($0.actionSetID, $0.triggerID) }, uniquingKeysWith: { first, _ in first }), initial: true) { _, sets in
                home.recordedActionSets = sets
            }
    }
}

/// Which model a request goes to (12b): Private Cloud by default; on device when Private Cloud
/// isn't available, or once when it fails to answer. The draft's line says which ran.
struct ModelRoute: Equatable {
    struct Unavailable: Error, Equatable { let reason: String }

    let choice: AutomationModelChoice
    /// On device because Private Cloud couldn't answer.
    let fellBack: Bool

    static func plan(_ choice: AutomationModelChoice,
                     state: (AutomationModelChoice) -> AutomationModelState) -> Result<ModelRoute, Unavailable> {
        switch state(choice) {
        case .available:
            return .success(ModelRoute(choice: choice, fellBack: false))
        case .unavailable(let reason):
            if choice == .privateCloud, state(.onDevice) == .available {
                return .success(ModelRoute(choice: .onDevice, fellBack: true))
            }
            return .failure(Unavailable(reason: reason))
        }
    }

    /// After Private Cloud threw: on device, if it can answer. Never a second fallback.
    func fallback(after error: any Error, state: (AutomationModelChoice) -> AutomationModelState) -> ModelRoute? {
        guard choice == .privateCloud, !(error is CancellationError), state(.onDevice) == .available else { return nil }
        return ModelRoute(choice: .onDevice, fellBack: true)
    }

    /// "Private Cloud · 2.1 s", or "On Device · Fallback · 1.2 s".
    func line(seconds: Double) -> String {
        let time = "\(seconds.formatted(.number.precision(.fractionLength(1)))) s"
        return fellBack ? "\(choice.label) · \(String(localized: "Fallback")) · \(time)" : "\(choice.label) · \(time)"
    }
}
