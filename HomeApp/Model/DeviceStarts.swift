import Foundation

// F3.29 - Timeline Tweaks, T16 and T18: which automations another device starts, and what that device is
// called, in any room of the home. Only for showing: a room's own draft stays as it was read, so what can be
// edited, saved or offered goes by the same things as before.

nonisolated enum DeviceStarts {
    /// Whether a device can be what starts it, one that can't be seen or read included. Not a time or a person.
    static func isDevice(_ start: AutomationDraft.Start) -> Bool {
        switch start {
        case .time, .sun, .lastPersonLeaves: false
        case .unknown(let kind): kind != HomeAutomations.people && kind != HomeAutomations.location
        case .presence, .reading, .button, .power: true
        }
    }

    /// What starts it, by name: "Living Room Remote, double press". Nil where there's nothing to name, so the row
    /// keeps what it says about that. One of several that can't be named is still said.
    static func text(_ automation: HomeAutomations.Automation, in home: HomeAutomations) -> String? {
        let starts = automation.allStarts.filter { if case .unknown = $0 { false } else { true } }
        let names = starts.map { name($0, home) } + automation.unusualStarts.map { name($0, home) }
        let known = names.compactMap(\.self)
        guard !known.isEmpty else { return nil }
        // An unusual one is among the others too.
        let isWhole = known.count == names.count && automation.otherStarts.count <= automation.unusualStarts.count
        return (known + (isWhole ? [] : [String(localized: "something this app can’t read")])).joined(separator: String(localized: ", or "))
    }

    private static func name(_ start: AutomationDraft.Start, _ home: HomeAutomations) -> String? {
        let vocabulary = home.vocabulary
        switch start {
        case .button(let id, let press):
            guard let name = button(id, home) else { return nil }
            return switch press {
            case .single: String(localized: "\(name), single press")
            case .double: String(localized: "\(name), double press")
            case .long: String(localized: "\(name), long press")
            }
        case .power(let id, let on):
            guard let name = vocabulary.target(id)?.name else { return nil }
            return on ? String(localized: "\(plain(name)) turns on") : String(localized: "\(plain(name)) turns off")
        case .presence(let id, _, _), .reading(let id, _, _):
            return vocabulary.sensor(id) == nil ? nil : plain(AutomationText.start(start, vocabulary))
        case .time, .sun, .lastPersonLeaves: return SuggestionText.start(start, vocabulary)
        case .unknown: return nil
        }
    }

    private static func name(_ start: HomeAutomations.UnusualStart, _ home: HomeAutomations) -> String? {
        switch start {
        case .anyPress(let id): button(id, home).map { String(localized: "\($0), any press") }
        case .contact(let id, let open):
            home.vocabulary.contact(id).map { open ? String(localized: "\(plain($0.name)) opens") : String(localized: "\(plain($0.name)) closes") }
        }
    }

    private static func button(_ id: String, _ home: HomeAutomations) -> String? { home.buttonNames[id] ?? home.vocabulary.button(id).map { plain($0.name) } }

    /// Without the room where the device's own name says it: not "Living Room Remote in Living Room".
    static func plain(_ text: String) -> String {
        guard let place = text.range(of: " in ", options: .backwards) else { return text }
        let name = text[..<place.lowerBound], rest = text[place.upperBound...]
        // What comes after the room ("in Den detects someone") stays.
        guard let room = stride(from: rest.count, to: 0, by: -1).lazy.map({ rest.prefix($0) })
            .first(where: { room in (rest.dropFirst(room.count).first.map { $0 == " " } ?? true) && name.localizedStandardContains(room) }) else { return text }
        return String(name) + rest.dropFirst(room.count)
    }

    /// Every remote's buttons as its popover calls them, with the remote's name, and another room's with that
    /// room, unless the name has it.
    static func buttonNames(_ rooms: [RoomSnapshot], here: String) -> [String: String] {
        var names: [String: String] = [:]
        for room in rooms {
            for fixture in room.fixtures where fixture.kind == .button {
                let remote = Remote(fixture: fixture, room: room)
                let device = room.id == here ? fixture.name : plain(String(localized: "\(fixture.name) in \(room.name)"))
                for key in remote.keys { names[key.id] = remote.isSingle ? device : String(localized: "\(device), \(key.name)") }
            }
        }
        return names
    }
}
