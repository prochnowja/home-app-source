import Foundation
import FoundationModels

/// What proposes changes from a light's facts (P4, S7): Apple Intelligence on a device, and a
/// stand-in for the sample home. It returns its answer as JSON, which code reads and checks.
protocol SuggestionWriter: AnyObject {
    func state(_ choice: AutomationModelChoice) -> AutomationModelState
    /// Whether the model can read all this at once and still answer. True when it can't be told:
    /// `answer` then throws `SuggestionTooLong` if it turns out not to.
    func fits(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async -> Bool
    func answer(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async throws -> String
}

extension SuggestionWriter {
    func fits(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async -> Bool { true }
}

/// The facts are more than the model can read at once.
struct SuggestionTooLong: Error {}

/// The same models as the automation builder, limited to the changes this app knows and the names
/// in the facts (S8).
extension FoundationModelsWriter: SuggestionWriter {
    /// Kept free for the answer: three suggestions of three changes each, with their sentences.
    private static let answerTokens = 1000

    /// Counted by the model's own tokenizer (iOS 26.4): what it's told, the schema and the facts all
    /// share its context with the answer. Private Cloud's has no counter, and is far larger.
    func fits(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async -> Bool {
        guard choice == .onDevice else { return true }
        do {
            let tokens = try await Self.tokens(facts, instructions: instructions)
            Log.debug("suggest changes: \(tokens) tokens of \(SystemLanguageModel.default.contextSize), \(facts.detail)")
            return tokens + Self.answerTokens <= SystemLanguageModel.default.contextSize
        } catch {
            Log.debug("suggest changes: tokens not counted: \(error)")
            return true
        }
    }

    static func tokens(_ facts: SuggestionFacts, instructions: String) async throws -> Int {
        let model = SystemLanguageModel.default
        return try await model.tokenCount(for: Instructions(instructions))
            + model.tokenCount(for: SuggestionSchema.make(for: facts))
            + model.tokenCount(for: SuggestionPrompt.prompt(facts))
    }

    func answer(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async throws -> String {
        let schema = try SuggestionSchema.make(for: facts)
        do {
            let response = try await session(choice, instructions: instructions).respond(to: SuggestionPrompt.prompt(facts), schema: schema)
            return response.content.jsonString
        } catch LanguageModelError.contextSizeExceeded {
            throw SuggestionTooLong()
        }
    }
}

/// The guided-generation schema for one light: a kind of change is there only when the facts have
/// something it could be about.
enum SuggestionSchema {
    static func make(for facts: SuggestionFacts) throws -> GenerationSchema {
        typealias Schema = DynamicGenerationSchema
        func choice(_ name: String, _ values: [String]) -> Schema { Schema(name: name, anyOf: values) }
        func kind(_ value: String) -> Schema.Property { .init(name: "kind", schema: choice("\(value)Kind", [value])) }
        func int(_ range: ClosedRange<Int>) -> Schema { Schema(type: Int.self, guides: [.range(range)]) }
        // Its power, and a brightness only for a light that has one.
        func power(_ owner: String) -> [Schema.Property] {
            [.init(name: "power", schema: choice("\(owner)Power", ["on", "off"]))]
                + (facts.light.hasLevel ? [.init(name: "level", description: "brightness when on; leave out when off", schema: int(1...100), isOptional: true)] : [])
        }
        func between(_ owner: String) -> Schema {
            Schema(name: "\(owner)Between", description: "From one time to another, past midnight when the second is earlier", properties: [
                .init(name: "fromHour", schema: int(0...23)), .init(name: "fromMinute", schema: int(0...59)),
                .init(name: "toHour", schema: int(0...23)), .init(name: "toMinute", schema: int(0...59)),
            ])
        }
        let readable = facts.automations.filter { $0.whyLeftAlone == nil }, off = readable.filter { !$0.isInUse }

        var changes: [Schema] = []
        if !readable.isEmpty {
            changes.append(Schema(name: "AddLight", description: "Have an automation there is also set this light", properties: [
                kind("addLight"), .init(name: "automation", schema: choice("AddLightAutomation", readable.map(\.name))),
            ] + power("AddLight")))
            changes.append(Schema(name: "ChangeHours", description: "Change the hours an automation there is may run", properties: [
                kind("changeHours"), .init(name: "automation", schema: choice("ChangeHoursAutomation", readable.map(\.name))),
                .init(name: "anyHour", description: "true to run at any hour", schema: Schema(type: Bool.self)),
                .init(name: "between", description: "its new hours, unless it's any hour", schema: between("ChangeHours"), isOptional: true),
            ]))
        }
        let starts = facts.sensorID == nil ? SuggestionPrompt.starts.filter { !["roomEmpties", "someoneDetected"].contains($0) } : SuggestionPrompt.starts
        changes.append(Schema(name: "NewAutomation", description: "A new automation that sets only this light", properties: [
            kind("newAutomation"), .init(name: "start", schema: choice("NewStart", starts)),
            .init(name: "hour", description: "for a time", schema: int(0...23), isOptional: true),
            .init(name: "minute", description: "for a time", schema: int(0...59), isOptional: true),
            .init(name: "offsetMinutes", description: "for sunrise and sunset: negative before, positive after", schema: int(-240...240), isOptional: true),
            .init(name: "waitMinutes", description: "leave out: automations can't wait", schema: int(0...240), isOptional: true),
            .init(name: "between", description: "only between these times; leave out for any hour", schema: between("New"), isOptional: true),
        ] + power("New")))
        if !off.isEmpty {
            changes.append(Schema(name: "TurnOnAutomation", description: "Turn on an automation that's off", properties: [
                kind("turnOnAutomation"), .init(name: "automation", schema: choice("TurnOnAutomationName", off.map(\.name))),
            ]))
        }
        if !facts.scenes.isEmpty {
            changes.append(Schema(name: "AddToScene", description: "Have a scene there is also set this light", properties: [
                kind("addToScene"), .init(name: "scene", schema: choice("SceneName", facts.scenes.map(\.name))),
            ] + power("AddToScene")))
        }
        let suggestion = Schema(name: "Suggestion", properties: [
            .init(name: "reason", description: "one short sentence, without numbers or times", schema: Schema(type: String.self)),
            .init(name: "changes", description: "usually one; more when they only work together",
                  schema: Schema(arrayOf: Schema(name: "Change", anyOf: changes), minimumElements: 1, maximumElements: 3)),
        ])
        let root = Schema(name: "Suggestions", properties: [
            .init(name: "suggestions", description: "empty when nothing needs to change",
                  schema: Schema(arrayOf: suggestion, minimumElements: 0, maximumElements: SuggestionReader.limit)),
        ])
        return try GenerationSchema(root: root, dependencies: [])
    }
}
