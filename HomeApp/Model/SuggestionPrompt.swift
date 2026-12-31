import Foundation

/// What Suggest Changes asks the model (P4, S7, S8). The facts are found by code and the answer is
/// checked by code; the model only picks what to propose.
nonisolated enum SuggestionPrompt {
    /// The instructions a run gives the model, and whether they were edited in Settings (R16).
    struct Instructions: Equatable, Sendable {
        var text: String
        var isEdited: Bool

        static let original = Instructions(text: SuggestionPrompt.original, isEdited: false)
    }

    static let original = """
        You look at how one light in a home was used and suggest changes to the home's automations or scenes.
        The goal: less time with the light on in an empty room, without making the room dark for someone who is in it.
        Turning the light off goes with the room emptying. Turning it on goes with someone coming in. Never the other way round: never turn it on \
        with anything that runs when the room empties, and never turn it off with anything that runs when someone comes in.
        You get facts found by the app, starting with what it worked out itself. Use only those facts.
        Suggest at most three changes, the most useful first, and only what the facts call for. If the light was hardly on in the empty room, or \
        something already handles it, suggest nothing: an empty list is a good answer.
        If nothing turns the light off when the room empties, add it, off, to an automation that already runs when the room empties. Suggest a new \
        automation only if there is none.
        If an automation already turns it off when the room empties, but it was left on outside that automation's hours, change those hours to take in \
        the times it was left on.
        Suggest turning the light on only when nothing turns it on now, and only in the same suggestion as turning it off when the room empties. \
        Pick one automation that runs when someone comes in, the one with the longest hours and the fewest conditions, and use the light's usual brightness.
        Never set the light the opposite way to what an automation or scene already does to it, or two ways in one suggestion.
        Never add to, turn on or lengthen the hours of anything that unlocks a lock, opens a door or garage door, or turns off a security system.
        Between 22:00 and 06:00 the room can read as empty while someone sleeps, so being on in the empty room then isn't proof on its own.
        An automation that's paused comes back on by itself: don't turn it on.
        When an automation's actions are a scene, change that scene instead of the automation.
        An automation can't wait some minutes before it runs. Never suggest a wait.
        Give each suggestion one short sentence of reason. Don't put numbers, times or lengths of time in it: the app adds those.
        """

    static func prompt(_ facts: SuggestionFacts) -> String { facts.text }

    static let starts = ["roomEmpties", "someoneDetected", "time", "sunrise", "sunset"]
}

/// The instructions as edited in Settings, for the Setup role only (R16). Kept on this device, in
/// its defaults. They're only what the model is told: the facts, the answer's shape and every
/// check are code, whatever they say.
nonisolated enum SuggestionPromptSettings {
    static let textKey = "suggestionPrompt"
    /// The original it was edited from, to tell when a later build has another.
    static let editedFromKey = "suggestionPromptEditedFrom"

    static func current(role: AppRole = .current, defaults: UserDefaults = .standard) -> SuggestionPrompt.Instructions {
        guard role == .setup, let text = defaults.string(forKey: textKey), !isBlank(text), text != SuggestionPrompt.original else { return .original }
        return .init(text: text, isEdited: true)
    }

    static func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// False, with nothing changed, for blank text. The original's own text is the same as Reset.
    @discardableResult
    static func save(_ text: String, defaults: UserDefaults = .standard) -> Bool {
        guard !isBlank(text) else { return false }
        guard text != SuggestionPrompt.original else {
            reset(defaults: defaults)
            return true
        }
        defaults.set(text, forKey: textKey)
        defaults.set(SuggestionPrompt.original, forKey: editedFromKey)
        return true
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: textKey)
        defaults.removeObject(forKey: editedFromKey)
    }

    /// The prompt in use was edited from an original this build no longer has.
    static func originalHasChanged(defaults: UserDefaults = .standard) -> Bool {
        current(role: .setup, defaults: defaults).isEdited && defaults.string(forKey: editedFromKey) != SuggestionPrompt.original
    }
}
