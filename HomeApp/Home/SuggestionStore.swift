import Foundation
import Observation

/// The suggestions waiting to be looked at (P4, S14): kept on this device until Not Now or another
/// run about the same light or room. They name the home's devices, so they stay in a file of the
/// app's own, left out of backups, and never go to iCloud or the log.
@Observable
final class SuggestionStore {
    private(set) var suggestions: [Suggestion] = []
    /// The card that's open in a room's Automations list.
    var opened: UUID?
    /// The one being made or undone: only one at a time, and it stays until that's settled.
    private(set) var writing: UUID?
    /// The automation editor is saving, which waits for the same turn.
    private(set) var isEditorSaving = false
    /// Nothing else can be written now, by a card or the editor.
    var isBusy: Bool { writing != nil || isEditorSaving || stepWriting != nil }
    /// The automations a step of the standard set is writing, or undoing (W2a, G27).
    private(set) var stepWriting: Set<String>?
    /// The room's rows stay as they are while a card, or a step, writes.
    var isWritingHome: Bool { writing != nil || stepWriting != nil }

    /// Whether this automation is being written, so it can't be paused or stopped meanwhile.
    func isWriting(_ automationID: String) -> Bool { writingAutomation == automationID || stepWriting?.contains(automationID) == true }
    /// The automation being written, which can't be paused or stopped meanwhile.
    var writingAutomation: String? { writing.flatMap { self[$0] }.flatMap { $0.automationID ?? $0.outcome?.undo?.triggerID } }

    /// The card its room still has to scroll to, once.
    private(set) var scrollsTo: UUID?
    /// What answers a run: Apple Intelligence, or the sample home's stand-in.
    @ObservationIgnored var makeWriter: () -> any SuggestionWriter = { FoundationModelsWriter() }

    /// Those a room's setup rows or standard automations do already (W2a, H9), by room, as last
    /// worked out. They're neither shown nor counted.
    private(set) var covered: [String: Set<UUID>] = [:]

    /// Nil keeps them in memory: the sample home, tests and previews.
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        // From another version of the app, they're run again rather than guessed at.
        // An earlier build's could hold two automations' changes, and can't be split without its facts.
        suggestions = ((try? JSONDecoder().decode([Suggestion].self, from: data)) ?? []).compactMap { suggestion in
            guard suggestion.draft != nil else { return nil }
            var suggestion = suggestion
            if suggestion.outcome?.state == .making {
                // The app closed in the middle of it, so what came of it isn't known.
                suggestion.outcome = SuggestionOutcome(state: .left, lines: [
                    String(localized: "The app closed before this finished. Check \(suggestion.draft?.name ?? suggestion.title) in the Home app.")], isCareful: true)
            }
            return suggestion
        }
        dropNotWorth()
    }

    /// Those from before there was a bar go away as they're read (F3b, R10), judged as the run
    /// suggested them, with every light in. One that turns a light back on goes with the one that
    /// turned it off, unless something else does.
    private func dropNotWorth() {
        let gone = suggestions.filter { suggestion in
            guard suggestion.isOpen, let draft = suggestion.draft else { return false }
            let plan = draft.wholeSuggestion
            return plan.turnsLightsOff && !plan.fixes.isEnough
        }
        guard !gone.isEmpty else { return }
        for suggestion in gone { dismiss(suggestion.id) }
    }

    static var defaultFile: URL { .applicationSupportDirectory.appending(path: "Suggestions/suggestions.json") }

    /// A room's, for the Setup role only, as the action is (S1).
    func suggestions(in roomID: String, role: AppRole = .current) -> [Suggestion] {
        role == .setup ? suggestions.filter { $0.roomID == roomID } : []
    }

    /// A room's in its list: without what's covered (W2a, H9).
    func shown(in roomID: String, role: AppRole = .current) -> [Suggestion] { suggestions(in: roomID, role: role).filter { !isCovered($0) } }

    func isCovered(_ suggestion: Suggestion) -> Bool { suggestion.isOpen && covered[suggestion.roomID]?.contains(suggestion.id) == true }

    func setCovered(_ ids: Set<UUID>, in roomID: String) {
        guard covered[roomID] ?? [] != ids else { return }
        covered[roomID] = ids
        if let opened, ids.contains(opened) { self.opened = nil }
    }

    /// Those still waiting for someone to decide, which the sparkle counts (T9).
    func waiting(in roomID: String, role: AppRole = .current) -> [Suggestion] { shown(in: roomID, role: role).filter(\.isOpen) }

    subscript(id: UUID) -> Suggestion? { suggestions.first { $0.id == id } }

    /// Opens a suggestion's card, for its room to scroll to.
    func show(_ id: UUID) {
        opened = id
        scrollsTo = id
    }

    /// The card this room still has to scroll to, if one was just asked for.
    func scroll(in roomID: String) -> UUID? {
        scrollsTo.flatMap { id in suggestions.contains { $0.id == id && $0.roomID == roomID } ? id : nil }
    }

    /// It's in view: coming back to the room doesn't scroll there again.
    func didScroll() { scrollsTo = nil }

    /// A finished run's, in place of the older ones about the same lights. `keeping`: lights it
    /// couldn't look at, whose older ones stay. A room's run also takes away those for lights no
    /// longer in the room; a light's leaves the others' part of one they shared.
    func replace(_ lights: [String], in roomID: String, isRoom: Bool, keeping: Set<String> = [], with new: [Suggestion]) {
        let looked = Set(lights).subtracting(keeping)
        func stays(_ suggestion: Suggestion) -> [Suggestion] {
            guard suggestion.roomID == roomID, suggestion.id != writing else { return [suggestion] }
            let about = Set(suggestion.lights.map(\.id))
            let isStale = isRoom ? about.isDisjoint(with: keeping) : !about.isDisjoint(with: looked)
            guard isStale || !about.isDisjoint(with: looked) else { return [suggestion] }
            // One that was made has nothing left to suggest for its other lights.
            guard suggestion.isOpen else { return [] }
            return suggestion.without(about.filter { isRoom ? !keeping.contains($0) : looked.contains($0) })
        }
        suggestions = suggestions.flatMap(stays) + new
        if let opened, !suggestions.contains(where: { $0.id == opened }) { self.opened = nil }
        refresh(roomID)
    }

    /// Not Now. One that turns a light off takes the one that turns it back on with it (T0c),
    /// unless something else turns that light off.
    func dismiss(_ id: UUID) {
        guard id != writing, let gone = self[id] else { return }
        suggestions.removeAll { $0.id == id }
        suggestions = suggestions.flatMap { on -> [Suggestion] in
            guard on.roomID == gone.roomID, on.isOpen, on.id != writing, let plan = on.draft?.wholePlan else { return [on] }
            let others = suggestions.filter { $0.roomID == gone.roomID && $0.id != on.id }.reduce(into: Set<String>()) { $0.formUnion($1.turnsOff) }
            let alone = gone.turnsOff.intersection(on.turnsOn).subtracting(others)
                .filter { id in plan.light(id).map { plan.turnsOffNow($0) == nil } ?? true }
            return alone.isEmpty ? [on] : on.without(alone)
        }
        if let opened, self[opened] == nil { self.opened = nil }
        refresh(gone.roomID)
    }

    /// Done, on one that was made or left changed: the ones beside it stay (T0c).
    func finish(_ id: UUID) {
        guard id != writing, let done = self[id], !done.isOpen else { return }
        suggestions.removeAll { $0.id == id }
        if opened == id { opened = nil }
        refresh(done.roomID)
    }

    /// A square, a chip's hours or a level (T1, T2): kept, and everything on the card worked out
    /// again (T3).
    func tweak(_ id: UUID, _ change: (inout SuggestionDraft) -> Void) {
        guard id != writing, let index = suggestions.firstIndex(where: { $0.id == id }), suggestions[index].isOpen,
              var draft = suggestions[index].draft else { return }
        change(&draft)
        guard draft != suggestions[index].draft else { return }
        suggestions[index].draft = draft
        suggestions[index].outcome = nil
        refresh(suggestions[index].roomID)
    }

    /// Works a room's cards out again beside each other, and keeps them.
    private func refresh(_ roomID: String) {
        // Twice: a card's Why names the one it goes with by what that one says now.
        for index in suggestions.indices where suggestions[index].roomID == roomID && suggestions[index].isOpen { suggestions[index].refresh(beside: suggestions) }
        for index in suggestions.indices where suggestions[index].roomID == roomID { suggestions[index] = suggestions[index].related(to: suggestions) }
        save()
    }

    // MARK: For making one (SuggestionMaker)

    /// Takes the only turn there is to write; false while another has it.
    func begin(_ id: UUID) -> Bool {
        guard !isBusy, self[id] != nil else { return false }
        writing = id
        return true
    }

    /// The same turn, for the editor's Save.
    func beginEditorSave() -> Bool {
        guard !isBusy else { return false }
        isEditorSaving = true
        return true
    }

    func endEditorSave() { isEditorSaving = false }

    /// The same turn, for a step of the standard set (W2a, G27).
    func beginStep(_ automationIDs: Set<String>) -> Bool {
        guard !isBusy else { return false }
        stepWriting = automationIDs
        return true
    }

    /// The one it just made can't be stopped before the old ones are done either.
    func addToStep(_ automationID: String) { stepWriting?.insert(automationID) }

    func endStep() { stepWriting = nil }

    /// Those about automations a step changed no longer fit, in any room (W2a, G28).
    func forget(automations ids: Set<String>) {
        forget(Set(suggestions.filter { suggestion in
            [suggestion.automationID, suggestion.outcome?.undo?.triggerID].contains { $0.map(ids.contains) ?? false }
        }.map(\.id)))
    }

    /// Those a row that was just set up does already, new automations included (W2a, H9).
    func forget(_ ids: Set<UUID>) {
        let gone = suggestions.filter { $0.id != writing && ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        suggestions.removeAll { suggestion in gone.contains { $0.id == suggestion.id } }
        if let opened, self[opened] == nil { self.opened = nil }
        for room in Set(gone.map(\.roomID)) { refresh(room) }
    }

    /// The room was left, or something else changed: what's plainly made goes, with its Undo (W2a, H7).
    func finishPlain(in roomID: String) {
        for suggestion in suggestions where suggestion.roomID == roomID && suggestion.id != writing && suggestion.isPlainlyMade && !suggestion.saysMore { finish(suggestion.id) }
    }

    /// The room was left: everything starts folded the next time, but for one that's still to be shown.
    func leave(_ roomID: String) {
        finishPlain(in: roomID)
        if let opened, opened != scrollsTo, self[opened]?.roomID == roomID { self.opened = nil }
    }

    /// What came of it, in the card and the file. `adopt`: what the home reads now, for every
    /// card's facts, so this app's own change isn't taken for someone else's (T6).
    func settle(_ id: UUID, _ outcome: SuggestionOutcome?, adopt: (inout SuggestionFacts) -> Void = { _ in }) {
        guard let index = suggestions.firstIndex(where: { $0.id == id }) else { return }
        suggestions[index].outcome = outcome
        let room = suggestions[index].roomID
        func adopted(_ suggestion: Suggestion) -> Suggestion {
            var suggestion = suggestion
            if var draft = suggestion.draft {
                for index in draft.facts.indices {
                    let names = draft.facts[index].takenNames
                    adopt(&draft.facts[index])
                    // A room's own cards were numbered past each other when they were made.
                    if suggestion.roomID == room { draft.facts[index].takenNames = names }
                }
                suggestion.draft = draft
            }
            suggestion.parts = suggestion.parts.map(adopted)
            return suggestion
        }
        suggestions = suggestions.map(adopted)
        for room in Set(suggestions.map(\.roomID)) { refresh(room) }
    }

    /// For the one being written, which nobody else can tweak.
    func tweakWhileWriting(_ id: UUID, _ change: (inout SuggestionDraft) -> Void) {
        guard writing == id, let index = suggestions.firstIndex(where: { $0.id == id }), var draft = suggestions[index].draft else { return }
        change(&draft)
        suggestions[index].draft = draft
    }

    func end() { writing = nil }

    private func save() {
        guard let file else { return }
        do {
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The folder, since each save makes the file again.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(suggestions).write(to: file, options: .atomic)
        } catch {
            Log.debug("suggestions: couldn't save")
        }
    }
}
