import Foundation
import FoundationModels

/// Which model writes: Private Cloud Compute by default, on device as the fallback or when the
/// Setup role turns Private Cloud off (12b).
enum AutomationModelChoice: Sendable {
    case onDevice, privateCloud

    var label: String {
        switch self {
        case .onDevice: String(localized: "On Device")
        case .privateCloud: String(localized: "Private Cloud")
        }
    }
}

/// Whether the chosen model can answer now; when not, a check line says why (A4).
enum AutomationModelState: Equatable, Sendable {
    case available
    case unavailable(String)
}

/// What builds a draft from a request and writes summaries: Apple Intelligence on a device, and a
/// stand-in for the sample home so every state shows without it (A10).
protocol AutomationWriter: AnyObject {
    func state(_ choice: AutomationModelChoice) -> AutomationModelState
    func draft(for request: String, vocabulary: AutomationVocabulary, automations: [RoomAutomation],
               choice: AutomationModelChoice) async throws -> AutomationDraft
    func summary(of description: String, choice: AutomationModelChoice) async throws -> String
}

/// Foundation Models, with a guided-generation schema built for the room (A4): each device,
/// sensor and button field can only be one of this room's names, and each start, condition and
/// step is one HomeKit can express. The prompt is the room's short summary and the request.
final class FoundationModelsWriter: AutomationWriter {
    func state(_ choice: AutomationModelChoice) -> AutomationModelState {
        switch choice {
        case .onDevice:
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable(String(localized: "Apple Intelligence isn't available on this device."))
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(String(localized: "Turn on Apple Intelligence in Settings to build automations."))
            case .unavailable(.modelNotReady):
                return .unavailable(String(localized: "Apple Intelligence is still getting ready. Try again soon."))
            case .unavailable:
                return .unavailable(String(localized: "Apple Intelligence isn't available right now."))
            }
        case .privateCloud:
            switch PrivateCloudComputeLanguageModel().availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable(String(localized: "Private Cloud Compute isn't available on this device."))
            case .unavailable:
                return .unavailable(String(localized: "Private Cloud Compute isn't ready. Try again soon."))
            }
        }
    }

    func draft(for request: String, vocabulary: AutomationVocabulary, automations: [RoomAutomation],
               choice: AutomationModelChoice) async throws -> AutomationDraft {
        let session = session(choice, instructions: AutomationPrompt.buildInstructions)
        let schema = try AutomationSchema.make(for: vocabulary)
        let prompt = AutomationPrompt.buildPrompt(request, vocabulary: vocabulary, automations: automations)
        let response = try await session.respond(to: prompt, schema: schema)
        return try AutomationPrompt.draft(fromJSON: response.content.jsonString, vocabulary: vocabulary)
    }

    func summary(of description: String, choice: AutomationModelChoice) async throws -> String {
        let session = session(choice, instructions: AutomationPrompt.summaryInstructions)
        let response = try await session.respond(to: description)
        return SummaryRule.clean(response.content)
    }

    func session(_ choice: AutomationModelChoice, instructions: String) -> LanguageModelSession {
        switch choice {
        case .onDevice: LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        case .privateCloud: LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: instructions)
        }
    }
}

/// The guided-generation schema for one room (`DynamicGenerationSchema`, since the choices are
/// the room's own names). Each kind of start and condition carries a one-word `kind` so the
/// answer says which it is.
enum AutomationSchema {
    static func make(for vocabulary: AutomationVocabulary) throws -> GenerationSchema {
        func kind(_ value: String, of owner: String) -> DynamicGenerationSchema.Property {
            .init(name: "kind", schema: DynamicGenerationSchema(name: "\(owner)Kind", anyOf: [value]))
        }
        func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
            DynamicGenerationSchema(name: name, anyOf: values)
        }
        func int(_ range: ClosedRange<Int>) -> DynamicGenerationSchema {
            DynamicGenerationSchema(type: Int.self, guides: [.range(range)])
        }
        let number = DynamicGenerationSchema(type: Double.self)
        let bool = DynamicGenerationSchema(type: Bool.self)

        var starts: [DynamicGenerationSchema] = []
        if !vocabulary.presence.isEmpty {
            starts.append(DynamicGenerationSchema(name: "SensorStart", description: "Someone is or isn't detected", properties: [
                kind("sensor", of: "SensorStart"),
                .init(name: "sensor", schema: choice("PresenceSensor", vocabulary.presence.map(\.name))),
                .init(name: "detected", description: "true when someone is detected, false when no one is", schema: bool),
                .init(name: "waitMinutes", description: "only if the request says for how long", schema: int(1...240), isOptional: true),
            ]))
        }
        starts.append(DynamicGenerationSchema(name: "TimeStart", description: "A time of day", properties: [
            kind("time", of: "TimeStart"), .init(name: "hour", schema: int(0...23)), .init(name: "minute", schema: int(0...59)),
        ]))
        starts.append(DynamicGenerationSchema(name: "SunStart", description: "Sunrise or sunset", properties: [
            kind("sun", of: "SunStart"), .init(name: "event", schema: choice("SunEvent", ["sunrise", "sunset"])),
            .init(name: "offsetMinutes", description: "negative before, positive after", schema: int(-240...240)),
        ]))
        if !vocabulary.readings.isEmpty {
            starts.append(DynamicGenerationSchema(name: "ReadingStart", description: "A reading goes above or below a value", properties: [
                kind("reading", of: "ReadingStart"), .init(name: "sensor", schema: choice("ReadingSensor", vocabulary.readings.map(\.name))),
                .init(name: "direction", schema: choice("Direction", ["above", "below"])),
                .init(name: "value", schema: number),
            ]))
        }
        if !vocabulary.airQuality.isEmpty {
            starts.append(DynamicGenerationSchema(name: "AirQualityStart", description: "The air quality gets worse or better", properties: [
                kind("airQuality", of: "AirQualityStart"),
                .init(name: "sensor", schema: choice("AirQualitySensor", vocabulary.airQuality.map(\.name))),
                .init(name: "level", schema: choice("AirQualityLevel", AutomationPrompt.airQualityLevels)),
            ]))
        }
        if !vocabulary.buttons.isEmpty {
            starts.append(DynamicGenerationSchema(name: "ButtonStart", description: "A button is pressed", properties: [
                kind("button", of: "ButtonStart"), .init(name: "button", schema: choice("Button", vocabulary.buttons.map(\.name))),
                .init(name: "press", schema: choice("Press", ["single", "double", "long"])),
            ]))
        }

        var conditions: [DynamicGenerationSchema] = [
            DynamicGenerationSchema(name: "TimeWindow", description: "Only between two times", properties: [
                kind("timeWindow", of: "TimeWindow"), .init(name: "fromHour", schema: int(0...23)), .init(name: "fromMinute", schema: int(0...59)),
                .init(name: "toHour", schema: int(0...23)), .init(name: "toMinute", schema: int(0...59)),
            ]),
            DynamicGenerationSchema(name: "SunWindow", description: "Only when it's dark, or only in daylight", properties: [
                kind("sun", of: "SunWindow"), .init(name: "when", schema: choice("Light", ["dark", "daylight"])),
            ]),
            DynamicGenerationSchema(name: "Home", description: "Only when someone is home, or no one is", properties: [
                kind("home", of: "Home"), .init(name: "who", schema: choice("Who", ["someone", "no one"])),
            ]),
            DynamicGenerationSchema(name: "Days", description: "Only on some days of the week", properties: [
                kind("days", of: "Days"),
                .init(name: "days", schema: DynamicGenerationSchema(arrayOf: choice("Weekday", AutomationPrompt.weekdays),
                                                                     minimumElements: 1, maximumElements: 7)),
            ]),
        ]
        if !vocabulary.readings.isEmpty {
            conditions.append(DynamicGenerationSchema(name: "ReadingCondition", description: "Only when a reading is above or below a value", properties: [
                kind("reading", of: "ReadingCondition"), .init(name: "sensor", schema: choice("ConditionSensor", vocabulary.readings.map(\.name))),
                .init(name: "direction", schema: choice("ConditionDirection", ["above", "below"])),
                .init(name: "value", schema: number),
            ]))
        }

        let step = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "device", schema: choice("Device", vocabulary.offered.map(\.name))),
            .init(name: "power", schema: choice("Power", ["on", "off"])),
            .init(name: "level", description: "for a light with brightness that turns on: the brightness that fits the request "
                  + "(ambient, warm or relaxing about 35, night about 10, bright or working 100); for a fan or purifier, "
                  + "its speed only if asked; for a humidifier, its mist only if asked; for a shade, how far open only if asked; leave out when off or for devices without one",
                  schema: int(1...100), isOptional: true),
        ] + (vocabulary.offered.contains(where: \.hasMode) ? [
            .init(name: "mode", description: "for a purifier that turns on: auto or manual, only if the request asks",
                  schema: choice("PurifierMode", ["auto", "manual"]), isOptional: true),
        ] : []) + (vocabulary.offered.contains(where: { $0.humidifier?.target != nil }) ? [
            // A humidifier's target humidity (22); 100 runs it continuously.
            .init(name: "target", description: "for a humidifier that turns on: the target humidity in percent the request "
                  + "asks for (100 runs it continuously); leave out otherwise",
                  schema: int(0...100), isOptional: true),
        ] : []))
        let root = DynamicGenerationSchema(name: "Automation", properties: [
            .init(name: "name", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "when", schema: DynamicGenerationSchema(name: "When", anyOf: starts)),
            .init(name: "onlyIf", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(name: "OnlyIf", anyOf: conditions),
                                                                  maximumElements: 4), isOptional: true),
            .init(name: "do", schema: DynamicGenerationSchema(arrayOf: step, minimumElements: 1, maximumElements: 12)),
            .init(name: "turnOffAfterMinutes", description: "only if the request says to turn it off after a while",
                  schema: int(AutomationChecks.turnOffAfterRange), isOptional: true),
        ])
        return try GenerationSchema(root: root, dependencies: [])
    }
}

/// The sample home's stand-in (`-sampleHome`): Build returns the sample draft after a moment,
/// and summaries come from the sample's own sentences, so the simulator shows every state
/// without Apple Intelligence (A10). It never runs outside the sample home.
final class SampleAutomationWriter: AutomationWriter {
    var unavailable = false
    /// How long Build takes; `-sampleDraft building` makes it long enough for a screenshot.
    var delay = Duration.milliseconds(1400)

    func state(_ choice: AutomationModelChoice) -> AutomationModelState {
        unavailable ? .unavailable(String(localized: "Turn on Apple Intelligence in Settings to build automations.")) : .available
    }

    func draft(for request: String, vocabulary: AutomationVocabulary, automations: [RoomAutomation],
               choice: AutomationModelChoice) async throws -> AutomationDraft {
        try await Task.sleep(for: delay)
        return SampleHomeStore.sampleDraft(.overlaps) ?? AutomationDraft(name: "", start: .unknown(""))
    }

    func summary(of description: String, choice: AutomationModelChoice) async throws -> String {
        try await Task.sleep(for: .milliseconds(500))
        return Self.sentences[description] ?? description
    }

    /// Sample sentences by the description they summarize.
    private static let sentences: [String: String] = {
        guard let room = SampleHomeStore().room else { return [:] }
        let vocabulary = AutomationVocabulary(room: room)
        var sentences: [String: String] = [:]
        for (draft, _) in SampleHomeStore.sampleDrafts {
            if let id = draft.triggerID, let text = SampleHomeStore.sampleSummaries[id] {
                sentences[AutomationText.describe(draft, in: vocabulary)] = text
            }
        }
        let drafts: [(SampleHomeStore.SampleDraft, String)] = [
            (.overlaps, "At night, if the room empties while someone's home, turns off the lamps, closet light and TV."),
            (.notResponding, "At 9 PM, turns on the humidifier and sets the purifier low."),
            (.cantSave, "After the room has been empty for 10 minutes, turns off the TV."),
            (.ambient, "When someone comes in after dark, turns on both lamps at 35%."),
        ]
        for (kind, text) in drafts {
            if let draft = SampleHomeStore.sampleDraft(kind) { sentences[AutomationText.describe(draft, in: vocabulary)] = text }
        }
        return sentences
    }()
}
