import Foundation
import SwiftData

// The seventh schema (12 - Room Automations and Builder, 2026-12-11). Adds each automation's
// one-sentence summary as a model of its own, so v6 stores move over with a lightweight stage and
// v6's models stay as they were. Plain values with defaults, so it can sync once iCloud sync is
// decided. Once shipped, frozen: never edit this model; add SchemaV8 and a stage in
// `HomeMigrationPlan` instead.

nonisolated enum SchemaV7: VersionedSchema {
    static let versionIdentifier = Schema.Version(7, 0, 0)
    static var models: [any PersistentModel.Type] {
        SchemaV6.models + [AutomationSummary.self]
    }

    /// One per automation the app has saved or summarized. The summary shown under an
    /// automation's name in the room's list: written by the model once
    /// when it's saved, and again only when the automation changes or on Regenerate. It's shown
    /// only while `fingerprint`, the plain description it was written from, still matches.
    @Model
    final class AutomationSummary {
        #Unique<AutomationSummary>([\.triggerID])

        /// The HomeKit trigger's UUID.
        var triggerID: String = ""
        /// The one sentence.
        var text: String = ""
        /// `AutomationText.describe` of the automation when the sentence was written.
        var fingerprint: String = ""
        var written: Date = Date.distantPast
        /// The action set this app made for the automation, when it made it; empty otherwise. Only
        /// such a set (when one automation runs it) is the app's to rename or change.
        var actionSetID: String = ""

        init(triggerID: String, text: String, fingerprint: String, written: Date = .now, actionSetID: String = "") {
            self.triggerID = triggerID
            self.text = text
            self.fingerprint = fingerprint
            self.written = written
            self.actionSetID = actionSetID
        }
    }
}

typealias AutomationSummary = SchemaV7.AutomationSummary
