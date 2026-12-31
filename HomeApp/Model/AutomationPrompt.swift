import Foundation

/// What the model is told, and how its answer becomes a draft (A4). The model sees only a short
/// summary of the room (its devices, sensors, buttons and current automations, by name, without
/// readings or any usage), and answers in a schema whose names are limited to these. Code then
/// maps the names back to HomeKit IDs and checks the result; the model never decides whether a
/// draft can be saved.
nonisolated enum AutomationPrompt {
    static let buildInstructions = """
        You turn one request into one HomeKit automation for a single room. Use only the devices, \
        sensors and buttons listed for the room. Fill When with what starts it, Only If with any \
        conditions the request gives, and Do with what it sets. Leave out anything the request \
        doesn't ask for. Times use a 24-hour clock. Name it in two to four words, in title case. \
        For every light with brightness that it turns on, choose the brightness that fits the \
        request: about 35% for ambient, warm, cozy, relaxing or accent lighting; about 10% for \
        night, late or sleep; 100% for bright, working, reading or cleaning; the level the \
        request gives when it gives one. Set a fan or purifier speed only if the request asks. \
        For a purifier, Auto lets it choose its own speed: set auto only if the request asks. \
        For a humidifier, set target to the humidity the request asks for, in percent (100 runs it \
        continuously), and its mist level only if the request asks. A request about the room's \
        humidity rising above or dropping below a percent uses a humidity reading. \
        For a shade, power off closes it and on opens it; set its level only if the request asks for \
        it partly open.
        """

    static let summaryInstructions = """
        You write the one-sentence summary shown under a home automation's name in a list. Use \
        only the facts given, start with when it runs, say times the way people say them \
        ("9 PM"), say every stretch of time it runs, and keep it under 25 words. Plain text only: no markdown, bullets, lists, \
        quotes or labels. Answer with the sentence only.
        """

    /// The room in a few lines: what each device can do, the sensors and buttons, and what the
    /// room's automations already do.
    static func roomSummary(_ vocabulary: AutomationVocabulary, automations: [RoomAutomation]) -> String {
        var lines = ["Room: \(vocabulary.roomName)."]
        if !vocabulary.offered.isEmpty {
            let devices = vocabulary.offered.map { target in
                if let humidifier = target.humidifier { return humidifierLine(target, humidifier) }
                if target.kind == .shade { return "\(target.name) (shade: on is open, off is closed, 1–99% open)" }
                let mode = target.hasMode ? ", auto or manual" : ""
                return target.hasLevel ? "\(target.name) (on, off, \(levelWord(target.kind)) 1–100%\(mode))" : "\(target.name) (on, off\(mode))"
            }
            lines.append("Devices: " + devices.joined(separator: "; ") + ".")
        }
        if !vocabulary.presence.isEmpty {
            lines.append("Presence sensors: " + vocabulary.presence.map(\.name).joined(separator: "; ") + ".")
        }
        if !vocabulary.readings.isEmpty {
            lines.append("Readings: " + vocabulary.readings.map { "\($0.name) (\(unit($0.kind)))" }.joined(separator: "; ") + ".")
        }
        if !vocabulary.airQuality.isEmpty {
            lines.append("Air quality (excellent, good, fair, inferior or poor): "
                         + vocabulary.airQuality.map(\.name).joined(separator: "; ") + ".")
        }
        if !vocabulary.buttons.isEmpty {
            lines.append("Buttons: " + vocabulary.buttons.map(\.name).joined(separator: "; ") + ".")
        }
        let current = automations.compactMap { automation in
            automation.draft.map { "\(automation.name): \(AutomationText.describe($0, in: vocabulary))" }
        }
        if !current.isEmpty { lines.append("Current automations: " + current.joined(separator: " | ")) }
        return lines.joined(separator: "\n")
    }

    static func buildPrompt(_ request: String, vocabulary: AutomationVocabulary, automations: [RoomAutomation]) -> String {
        roomSummary(vocabulary, automations: automations) + "\nRequest: " + request
    }

    // MARK: A start that's picked already (F3.29, T11)

    /// The words with the start that was held on the timeline, for the model.
    static func request(_ words: String, at start: AutomationDraft.Start, _ vocabulary: AutomationVocabulary) -> String {
        "\(words)\nIt starts when \(AutomationText.start(start, vocabulary)), unless the request says something else starts it."
    }

    /// The held start stays unless the words name another one: the model's guess is no reason to move it.
    static func keeping(_ start: AutomationDraft.Start, in draft: AutomationDraft, words: String) -> AutomationDraft {
        if namesStart(words), draft.group != .other { return draft }
        var draft = draft
        draft.start = start
        return draft
    }

    /// Whether these words say when it starts, or what starts it. A level, an "until" or a "for 10 minutes" doesn't.
    static func namesStart(_ words: String) -> Bool {
        let time = #"(?:\d{1,2}(?::\d{2})?\s*[ap]\.?m\b\.?|\d{1,2}:\d{2}|noon|midnight|sunrise|sunset|\d{1,2})"#
        let text = words.lowercased().replacingOccurrences(of: #"\b(?:until|till|til)\s+"# + time, with: "", options: .regularExpression)
        return [
            #"\b\d{1,2}(?::\d{2})?\s*[ap]\.?m\b"#, #"\b\d{1,2}:\d{2}\b"#, #"\bat \d{1,2}\b(?!\s*(?:%|percent|lux|degrees|°))"#,
            #"\b(?:noon|midnight|sunrise|sunset|dawn|dusk)\b"#, #"\b(?:when|whenever|once|as soon as|every time)\b"#,
            #"\b(?:someone|anyone|somebody|anybody|nobody|no one|motion|occupied|vacant|empty|empties|button|pressed|arrives?|leaves?)\b"#,
        ].contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// A humidifier as the model sees it (22): "Humidifier (humidifier: on, off, target humidity
    /// 30–100%, 100 is continuous, mist 1–100%)".
    private static func humidifierLine(_ target: AutomationVocabulary.Target, _ state: HumidifierState) -> String {
        var parts = ["humidifier: on, off"]
        if state.target != nil {
            let range = state.targetRange
            parts.append("target humidity \(range.lowerBound)–\(range.upperBound)%" + (range.upperBound >= 100 ? ", 100 is continuous" : ""))
        }
        if target.hasLevel { parts.append("mist 1–100%") }
        return "\(target.name) (" + parts.joined(separator: ", ") + ")"
    }

    private static func levelWord(_ kind: Device.Kind) -> String {
        switch kind {
        case .light, .outlet: "brightness"
        default: "speed"
        }
    }

    private static func unit(_ kind: SensorReading.Kind) -> String {
        switch kind {
        case .lightLevel: "lux"
        case .temperature: "°C"
        case .humidity: "%"
        default: "value"
        }
    }

    // MARK: The model's answer

    /// The model's answer as its JSON, every field optional: the schema says what's expected, and
    /// code doesn't trust it to.
    struct Answer: Decodable, Equatable, Sendable {
        struct When: Decodable, Equatable, Sendable {
            var kind: String?
            var sensor: String?
            var detected: Bool?
            var waitMinutes: Double?
            var hour: Double?
            var minute: Double?
            var event: String?
            var offsetMinutes: Double?
            var direction: String?
            var value: Double?
            var button: String?
            var press: String?
            /// An air quality start's level: one of `airQualityLevels` (17).
            var level: String?
        }

        struct OnlyIf: Decodable, Equatable, Sendable {
            var kind: String?
            var fromHour: Double?
            var fromMinute: Double?
            var toHour: Double?
            var toMinute: Double?
            var when: String?
            var who: String?
            var sensor: String?
            var direction: String?
            var value: Double?
            var days: [String]?
        }

        struct Step: Decodable, Equatable, Sendable {
            var device: String?
            var power: String?
            var level: Double?
            /// A purifier's "auto" or "manual" (17).
            var mode: String?
            /// A humidifier's target humidity in percent (22).
            var target: Double?
        }

        var name: String?
        var when: When?
        var onlyIf: [OnlyIf]?
        var `do`: [Step]?
        var turnOffAfterMinutes: Double?
    }

    /// The air quality start's choices, each one of `AirQualityLevels.states` (17).
    static let airQualityLevels = AirQualityLevels.states.map { AirQualityLevels.text(above: $0.above, value: $0.value) }

    /// Weekday names in the schema, Sunday first, as `Calendar` numbers them from 1.
    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// The draft from the model's JSON. Names are matched to this room's devices; anything that
    /// isn't is left out of Do, or makes the start unknown, so the checks show it.
    static func draft(fromJSON json: String, vocabulary: AutomationVocabulary) throws -> AutomationDraft {
        let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        return draft(from: answer, vocabulary: vocabulary)
    }

    static func draft(from answer: Answer, vocabulary: AutomationVocabulary) -> AutomationDraft {
        func sensor(_ name: String?, in sensors: [AutomationVocabulary.Sensor]) -> String? {
            sensors.first { $0.name == name }?.id
        }
        func int(_ value: Double?) -> Int? {
            value.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
        }

        var start = AutomationDraft.Start.unknown(String(localized: "something it couldn't place"))
        if let when = answer.when {
            switch when.kind {
            case "sensor":
                if let id = sensor(when.sensor, in: vocabulary.presence) {
                    let wait = int(when.waitMinutes).flatMap { $0 > 0 ? $0 : nil }
                    start = .presence(sensorID: id, detected: when.detected ?? true, waitMinutes: wait)
                }
            case "time":
                if let hour = int(when.hour) { start = .time(TimeOfDay(hour: hour, minute: int(when.minute) ?? 0)) }
            case "sun":
                if let sun = AutomationDraft.Sun(rawValue: when.event ?? "") {
                    start = .sun(sun, offsetMinutes: int(when.offsetMinutes) ?? 0)
                }
            case "reading":
                if let id = sensor(when.sensor, in: vocabulary.readings), let value = when.value {
                    start = .reading(sensorID: id, above: when.direction != "below", value: value)
                }
            case "airQuality":
                if let id = sensor(when.sensor, in: vocabulary.airQuality),
                   let index = airQualityLevels.firstIndex(of: when.level ?? "") {
                    let state = AirQualityLevels.states[index]
                    start = .reading(sensorID: id, above: state.above, value: state.value)
                }
            case "button":
                if let id = vocabulary.buttons.first(where: { $0.name == when.button })?.id {
                    let press: AutomationDraft.ButtonPress = switch when.press {
                    case "double": .double
                    case "long": .long
                    default: .single
                    }
                    start = .button(buttonID: id, press: press)
                }
            default:
                break
            }
        }

        var conditions: [AutomationDraft.Condition] = []
        for item in answer.onlyIf ?? [] {
            let condition: AutomationDraft.Condition?
            switch item.kind {
            case "timeWindow":
                if let fromHour = int(item.fromHour), let toHour = int(item.toHour) {
                    condition = .between(TimeOfDay(hour: fromHour, minute: int(item.fromMinute) ?? 0),
                                         TimeOfDay(hour: toHour, minute: int(item.toMinute) ?? 0))
                } else {
                    condition = nil
                }
            case "sun": condition = .dark(item.when != "daylight")
            case "home": condition = .anyoneHome(item.who != "no one")
            case "reading":
                condition = sensor(item.sensor, in: vocabulary.readings).flatMap { id in
                    item.value.map { .reading(sensorID: id, above: item.direction != "below", value: $0) }
                }
            case "days":
                let days = Set((item.days ?? []).compactMap { weekdays.firstIndex(of: $0).map { $0 + 1 } })
                condition = days.isEmpty ? nil : .days(days)
            default: condition = nil
            }
            // One of each kind; a second is the model repeating itself.
            if let condition, !conditions.contains(where: { $0.kind == condition.kind }) { conditions.append(condition) }
        }

        var steps: [AutomationDraft.Step] = []
        for item in answer.do ?? [] {
            guard let target = vocabulary.offered.first(where: { $0.name == item.device }),
                  !steps.contains(where: { $0.channelID == target.id }) else { continue }
            let on = item.power != "off"
            // A shade opens, closes or goes partway (F3.19).
            if target.kind == .shade {
                steps.append(.init(channelID: target.id, position: on ? int(item.level).map { min(max($0, 1), 100) } ?? 100 : 0))
                continue
            }
            var level = on && target.hasLevel ? int(item.level).map { min(max($0, 1), 100) } : nil
            // A dimmable light it turns on always gets a level (12d): the model's, else the
            // light's own, else full.
            if on, level == nil, target.hasLevel, target.kind == .light {
                level = target.level.map { min(max($0, 1), 100) } ?? 100
            }
            // A purifier's mode only when asked; Auto chooses its own speed (17).
            var mode: PurifierMode?
            if on, target.hasMode {
                switch item.mode {
                case "auto": mode = .auto
                case "manual": mode = .manual
                default: mode = nil
                }
            }
            if mode == .auto { level = nil }
            var step = AutomationDraft.Step(channelID: target.id, on: on, level: level, mode: mode)
            // A humidifier's target (22), inside its range; only when asked, else it keeps its own.
            if on, let humidifier = target.humidifier, humidifier.target != nil, let goal = int(item.target) {
                step.target = min(max(goal, humidifier.targetRange.lowerBound), humidifier.targetRange.upperBound)
            }
            steps.append(step)
        }

        let name = (answer.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AutomationDraft(name: name.isEmpty ? String(localized: "New Automation") : name, start: start,
                               conditions: conditions, steps: steps,
                               turnOffAfterMinutes: int(answer.turnOffAfterMinutes).flatMap { $0 > 0 ? $0 : nil })
    }
}
