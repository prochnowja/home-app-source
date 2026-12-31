import Foundation

// 30 - Automations in the Right Column (option B): the room's automations as a
// list, one row open at a time in place as the editor, the others folded to one line while it's
// open, and a new draft (from Build, or blank) open at the end of the list, after the groups.

nonisolated enum AutomationList {
    /// A row in the list: a saved automation by its trigger, or the new draft at the end.
    enum RowID: Hashable, Sendable {
        case automation(String)
        /// The same one again after a break in the day, by which break (F3f, X9).
        case again(String, Int)
        case draft
        /// A suggestion's own row or card (P4).
        case suggestion(UUID)
        /// A row of the standard set (W3).
        case standard(StandardRow)
        /// The same about a lock of another room, by that room (F53).
        case shared(String, StandardRow)
    }

    /// How a row shows.
    enum Look: Equatable, Sendable {
        /// Nothing is open: icon, name, summary, switch and chevron.
        case summary
        /// The open row: the editor.
        case open
        /// Another row is open: small icon, the name on one line, the switch.
        case folded
    }

    /// The open row: the automation the draft was opened from, or the new draft. At most one, as
    /// the builder holds one draft.
    static func openRow(_ draft: AutomationDraft?) -> RowID? {
        guard let draft else { return nil }
        return draft.triggerID.map(RowID.automation) ?? .draft
    }

    static func look(of row: RowID, draft: AutomationDraft?) -> Look {
        guard let open = openRow(draft) else { return .summary }
        return open == row ? .open : .folded
    }

    /// The open row shown at the end, after the groups: a new draft, or an opened automation
    /// that's no longer in the list (removed in Home while open), so it never goes out of sight
    /// while it holds Build locked.
    static func endRow(_ automations: [RoomAutomation], draft: AutomationDraft?) -> RowID? {
        switch openRow(draft) {
        case .draft: .draft
        case .automation(let id): automations.contains { $0.id == id } ? nil : .automation(id)
        // Never the open row: the builder doesn't hold one.
        case .again, .suggestion, .standard, .shared, nil: nil
        }
    }

    /// Where a suggestion goes (P4, S12; W2a, H1 to H3).
    enum Place: Equatable {
        /// Under the automation it changes, or the one it made.
        case under(String)
        /// At the end of the group its new automation would be in.
        case end(RoomAutomation.Group)
        /// In Suggestions at the top: about a scene, or an automation that isn't listed.
        case top
    }

    static func place(of suggestion: Suggestion, _ automations: [RoomAutomation]) -> Place {
        let changed = suggestion.automationID ?? suggestion.outcome?.undo?.triggerID
        if let id = changed, automations.contains(where: { $0.id == id }) { return .under(id) }
        for case .new(let start, _, _) in suggestion.draft?.changes ?? [] { return .end(AutomationDraft(name: "", start: start).group) }
        return .top
    }

    static func looseSuggestions(_ suggestions: [Suggestion], _ automations: [RoomAutomation]) -> [Suggestion] {
        suggestions.filter { place(of: $0, automations) == .top }
    }

    /// Every row in order: the groups in `AutomationLogic.sections` order, then the end row.
    static func rows(_ automations: [RoomAutomation], draft: AutomationDraft?) -> [RowID] {
        let saved = AutomationLogic.sections(automations).flatMap(\.automations).map { RowID.automation($0.id) }
        return saved + [endRow(automations, draft: draft)].compactMap { $0 }
    }
}

extension AutomationDraft {
    /// A blank automation (30, A5): the sparkle with an empty field. Nothing starts it and it does
    /// nothing yet, so it can't be saved until it has a When and a Do.
    static func blank() -> AutomationDraft {
        AutomationDraft(name: String(localized: "New Automation"), start: .unknown(""))
    }

    /// A new draft with only its When, from a remote's Add (27).
    static func starting(buttonID: String, press: ButtonPress) -> AutomationDraft {
        var draft = blank()
        draft.start = .button(buttonID: buttonID, press: press)
        return draft
    }

    /// No When picked yet (a blank draft): When shows + Add instead of a chip.
    var hasNoStart: Bool { start == .unknown("") }

    /// HomeKit gave it without a start (F3g, N6). It may have one that only Apple Home can see, so
    /// nothing says it never runs.
    var hasUnseenStart: Bool { start == .unknown(AutomationMapping.unseenStart) }

    /// Starts it this way from now on. With that, one without a start this app can see can be saved.
    mutating func begin(with start: Start) {
        if hasUnseenStart { unsupported.removeAll { $0 == AutomationMapping.missingStart } }
        self.start = start
    }

    /// Whether it waits for the dark: any level of light, or after sunset (F3g, N2).
    nonisolated func waitsForDark(_ vocabulary: AutomationVocabulary) -> Bool { conditions.contains { StandardRoom.isLightLevel($0, vocabulary) } }

    /// Any Time, or When Dark, with everything else it goes by as it was (F3g, N2).
    mutating func waitForDark(_ waits: Bool, by dark: Condition, _ vocabulary: AutomationVocabulary) {
        guard waits != waitsForDark(vocabulary) else { return }
        if waits { conditions.append(dark) } else { conditions.removeAll { StandardRoom.isLightLevel($0, vocabulary) } }
    }
}
