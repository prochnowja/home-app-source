#if DEBUG
import Foundation

/// The sample home's Templates page (F3.38, E14). In memory; nothing leaves the sample home.
/// - `-sampleTemplates <home|bedroom|common|interior|outside>` opens it on that template over Rooms.
/// - `-sampleTemplateOpen <add/part|rule/value>` opens the + list or a value on it, e.g. `add/vacant` or `mainLights/level`.
/// - `-sampleTemplateEdits <edits>` changes the templates first, with or without the page, separated by commas:
///   `bedroom/fansOn/on=1` adds a type, `bedroom/shades/on=0` removes a rule, `bedroom/mainLights/level=55` sets a value.
enum SampleTemplates {
    private static func argument(_ name: String) -> String? {
        ProcessInfo.processInfo.arguments.contains("-sampleHome") ? UserDefaults.standard.string(forKey: name) : nil
    }

    static var page: TemplatePage? { argument("sampleTemplates").flatMap(TemplatePage.init) }

    static var open: TemplatesPage.Opened? {
        guard let parts = argument("sampleTemplateOpen")?.split(separator: "/").map(String.init), parts.count == 2 else { return nil }
        if parts[0] == "add" { return TemplatePart(rawValue: parts[1]).map { .add($0) } }
        guard let rule = TemplateRule(rawValue: parts[0]), let value = TemplateValue(rawValue: parts[1]) else { return nil }
        return .value(rule, value)
    }

    static func edit(_ store: RoomTemplateStore) {
        for edit in argument("sampleTemplateEdits")?.split(separator: ",") ?? [] {
            let sides = edit.split(separator: "="), parts = (sides.first ?? "").split(separator: "/").map(String.init)
            guard sides.count == 2, let new = Int(sides[1]), parts.count == 3, let page = TemplatePage(rawValue: parts[0]), let rule = TemplateRule(rawValue: parts[1]) else { continue }
            if parts[2] == "on" { store.set(page, rule, isOn: new != 0) } else if let value = TemplateValue(rawValue: parts[2]) { store.set(page, rule, value, to: new) }
        }
    }
}
#endif
