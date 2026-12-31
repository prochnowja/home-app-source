import Foundation
import Observation

/// A scene being edited, or a new one (29). Nothing reaches HomeKit before `save`, and nothing is
/// kept before then either, the icon and the Bedtime choice included.
@Observable
final class SceneEditorModel: Identifiable {
    /// The scene as it was opened; nil for a new one.
    let reading: SceneReading?
    /// Its name and steps, in the shape the automation builder's step rows change. It has no start.
    var draft: AutomationDraft {
        didSet { if draft.name != oldValue.name { nameProblem = nil } }
    }
    var icon: SceneIcons.Choice
    var isBedtime: Bool

    struct Failure: Equatable {
        var text: String
        var isDelete = false
        /// Part of it stayed, so the scene isn't what the editor opened any more.
        var isStale = false
    }

    private let opened: AutomationDraft
    private let openedIcon: SceneIcons.Choice
    private let wasBedtime: Bool

    private(set) var isSaving = false
    /// Why the name can't be used, said under it.
    private(set) var nameProblem: String?
    /// Why it wasn't saved or deleted.
    private(set) var failure: Failure?

    /// A new scene: every device as it is now, but for those whose state isn't known (A4).
    init(newIn vocabulary: AutomationVocabulary) {
        reading = nil
        let start = Self.draft("", vocabulary.offered.filter(\.isKnown).map(AutomationOptions.currentStep))
        (draft, opened) = (start, start)
        (icon, openedIcon, isBedtime, wasBedtime) = (.init(), .init(), false, false)
    }

    init(_ reading: SceneReading, icon: SceneIcons.Choice = .init(), isBedtime: Bool = false) {
        self.reading = reading
        let start = Self.draft(reading.name, reading.steps)
        (draft, opened) = (start, start)
        (self.icon, openedIcon, self.isBedtime, wasBedtime) = (icon, icon, isBedtime, isBedtime)
    }

    private static func draft(_ name: String, _ steps: [AutomationDraft.Step]) -> AutomationDraft {
        AutomationDraft(name: name, start: .unknown(""), steps: steps)
    }

    var isNew: Bool { reading == nil }
    var isReadOnly: Bool { reading?.isReadOnly == true }
    /// Apple Home's own scenes keep theirs.
    var canRename: Bool { !isReadOnly && reading?.isBuiltIn != true }
    var canDelete: Bool { reading.map { !$0.isBuiltIn } ?? false }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: SceneSave {
        let name = reading?.isBuiltIn == true ? opened.name : self.name
        return SceneSave(sceneID: reading?.id, name: name, renames: !isNew && name != opened.name, original: reading?.steps ?? [], steps: draft.steps)
    }

    var hasChanges: Bool {
        draft.name != opened.name || icon != openedIcon || isBedtime != wasBedtime
            || !SceneSave(name: "", original: opened.steps, steps: draft.steps).changed.isEmpty
    }

    /// A name and at least one device; one it keeps elsewhere counts, since the scene still sets it.
    var canSave: Bool {
        !isReadOnly && !isSaving && !name.isEmpty && (!draft.steps.isEmpty || reading?.kept.isEmpty == false) && (isNew || hasChanges)
    }

    var runByText: String? { SceneSaveText.changing(runBy: (reading?.runBy ?? []).map { AccentNames.shown($0) }) }

    var keptText: String? { reading.flatMap { SceneReading.keptText($0.kept) } }

    // MARK: Devices

    /// The room's devices it doesn't set (A3). One hidden from the room isn't offered, as in the builder,
    /// nor one that's kept as it is, such as a light with only a hue: it's named there.
    func others(in vocabulary: AutomationVocabulary) -> [AutomationVocabulary.Target] {
        guard !isReadOnly else { return [] }
        let set = Set(draft.steps.map(\.channelID))
        // One the scene had can always go back in.
        let had = Set(opened.steps.map(\.channelID)), offered = Set(vocabulary.offered.map(\.id)).union(isNew ? [] : had)
        let kept = Set(reading?.kept.map(\.serviceID) ?? [])
        return vocabulary.targets.filter { offered.contains($0.id) && !set.contains($0.id) && !kept.contains($0.id) }
    }

    /// Adds a device as it is now, in the room's order.
    func add(_ target: AutomationVocabulary.Target, in vocabulary: AutomationVocabulary) {
        add(AutomationOptions.currentStep(target), in: vocabulary)
    }

    /// Adds these as off, for a light the scene leaves on (F3k, L6). One it sets already, or keeps as it
    /// is, stays; nothing is saved before the check mark.
    func turnOff(_ channelIDs: [String], in vocabulary: AutomationVocabulary) {
        let offered = Set(others(in: vocabulary).map(\.id))
        for id in channelIDs where offered.contains(id) { add(.init(channelID: id, on: false), in: vocabulary) }
    }

    private func add(_ step: AutomationDraft.Step, in vocabulary: AutomationVocabulary) {
        guard !draft.steps.contains(where: { $0.channelID == step.channelID }) else { return }
        let order = Dictionary(vocabulary.targets.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let steps = draft.steps + [step]
        draft.steps = steps.enumerated().sorted {
            (order[$0.element.channelID] ?? .max, $0.offset) < (order[$1.element.channelID] ?? .max, $1.offset)
        }.map(\.element)
    }

    /// Sets every device it has to how it is now (A5). One whose state isn't known keeps its value.
    func useRoomNow(_ vocabulary: AutomationVocabulary) {
        draft.steps = draft.steps.map { step in
            guard let target = vocabulary.target(step.channelID), target.isKnown else { return step }
            var now = AutomationOptions.currentStep(target)
            now.other = step.other
            return now
        }
    }

    // MARK: Saving

    /// What Delete Scene asks, with the automations that run the scene now rather than when it was opened (A10).
    func deleteText(in store: any HomeStore) -> String {
        let now = reading.map { store.sceneReading($0.id) ?? $0 }
        return SceneSaveText.deleting(runBy: (now?.runBy ?? []).map { AccentNames.shown($0) }, elsewhere: now?.kept.contains { $0.room != nil } == true)
    }

    /// The scene's ID once it's saved. `willRename` is called just before a new name is asked for,
    /// so its Bedtime or Good Morning choice and its runs go with it (F3c, N4).
    func save(in store: any HomeStore, icons: SceneIcons = .shared, defaultColor: SceneColor = .standard,
              willRename: () -> Void = {}, setBedtime: (_ isOn: Bool, _ name: String, _ id: String) -> Void = { _, _, _ in }) async -> String? {
        guard canSave else { return nil }
        (isSaving, nameProblem, failure) = (true, nil, nil)
        defer { isSaving = false }
        let request = request
        if request.renames { willRename() }
        switch await store.saveScene(request) {
        case .saved(let id):
            if icon != openedIcon {
                // Default takes the color with it, so the color goes last.
                icons.setSymbol(icon.symbol, for: id)
                icons.setColor(icon.color ?? defaultColor, for: id, default: defaultColor)
            }
            if isBedtime != wasBedtime { setBedtime(isBedtime, request.name, id) }
            return id
        case .badName(let text): nameProblem = text
        case .failed(let text): failure = Failure(text: text)
        case .partly(let text): failure = Failure(text: text, isStale: true)
        }
        return nil
    }

    /// True once it's gone.
    func delete(in store: any HomeStore) async -> Bool {
        guard canDelete, let id = reading?.id, !isSaving else { return false }
        (isSaving, nameProblem, failure) = (true, nil, nil)
        defer { isSaving = false }
        failure = await store.deleteScene(id).map { Failure(text: $0, isDelete: true) }
        return failure == nil
    }

    func clearFailure() { failure = nil }
}

extension AutomationVocabulary.Target {
    /// Whether its state now can be put in a scene: it's responding, and a shade has said where it is.
    nonisolated var isKnown: Bool { reachable && (kind != .shade || position != nil) }
}

extension RoomSnapshot {
    /// A room without scenes shows no scene button.
    nonisolated var hasSceneButton: Bool { !scenes.isEmpty || !automationScenes.isEmpty }

    /// New Scene… in the room's ••• menu, where there's no button to find it under (A1). Setup only.
    nonisolated func offersNewScene(_ role: AppRole = .current) -> Bool { role == .setup && !hasSceneButton }

    /// "Now: Bedtime" for a scene that isn't the room's bedtime scene, when another is, as on a scene's page.
    nonisolated func otherBedtime(than name: String, _ bedtimes: UsageBedtimes) -> String? {
        guard bedtimes.scene(in: UsageID.room(self.name)) != UsageID.scene(name) else { return nil }
        return bedtimeScene(bedtimes).map { String(localized: "Now: \($0.name)") }
    }
}
