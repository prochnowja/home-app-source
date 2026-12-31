import Foundation

// F3.38, E2 and E4: how the page says a template's values, what each can be, and what a room has of it. Pure.

nonisolated extension TemplateRule {
    /// What a chip and its popover say.
    func text(_ value: TemplateValue, _ now: Int) -> String {
        switch value {
        case .level: now == 0 ? String(localized: "Usual Level") : "\(now)%"
        case .speed: "\(now)%"
        case .lux: String(localized: "Below \(now) lux")
        case .turns: now == 1 ? String(localized: "On") : String(localized: "Off")
        case .auto: now == 1 ? String(localized: "Auto") : String(localized: "Off")
        case .tv: now == 1 ? String(localized: "Only If TV Is Off") : String(localized: "TV On or Off")
        case .dark: now == 1 ? String(localized: "When Dark") : String(localized: "Any Light")
        case .after: now == 0 ? String(localized: "At Sunset") : String(localized: "\(now) Min After")
        case .shut: now == 0 ? String(localized: "At Sunset") : SuggestionText.time(RoomDayUse.time(now))
        case .gap: String(localized: "Off After \(now) Min")
        case .end: String(localized: "Until \(SuggestionText.time(RoomDayUse.time(now)))")
        }
    }

    /// In a list, where the popover's title has said the rest.
    func option(_ value: TemplateValue, _ now: Int) -> String { value == .end ? SuggestionText.time(RoomDayUse.time(now)) : text(value, now) }
}

nonisolated extension TemplateValue {
    var name: String {
        switch self {
        case .level: String(localized: "Brightness")
        case .speed: String(localized: "Speed")
        case .lux: String(localized: "Dark Is Below")
        case .turns: String(localized: "Turns")
        case .auto: String(localized: "Set To")
        case .tv: String(localized: "TV")
        case .dark: String(localized: "Light Level")
        case .after: String(localized: "Starts")
        case .shut: String(localized: "Closes")
        case .gap: String(localized: "Off After")
        case .end: String(localized: "Ends")
        }
    }

    /// A slider's; nil for one that's a list.
    var range: ClosedRange<Int>? {
        switch self {
        case .level, .speed: 10...100
        case .lux: 5...100
        case .gap: 5...60
        default: nil
        }
    }

    var step: Int { self == .speed ? 10 : 5 }

    /// A list's, in its order.
    var options: [Int] {
        switch self {
        case .turns, .auto, .tv: [1, 0]
        case .dark: [0, 1]
        case .after: [0, 15, 30, 45, 60]
        case .shut: [0, 18 * 60, 20 * 60]
        case .end: [18 * 60, 18 * 60 + 30, 19 * 60, 20 * 60]
        case .level, .speed, .lux, .gap: []
        }
    }
}

nonisolated extension TemplatePage {
    /// When a part's suggestions run, beside its name.
    func hours(_ part: TemplatePart) -> String? {
        switch (self, part) {
        case (.bedroom, .occupied): String(localized: "Good Morning to Bedtime")
        case (.common, .occupied): String(localized: "First to Last Occupied")
        case (.interior, .occupied), (.common, .vacant), (.interior, .vacant): String(localized: "Any hour")
        default: nil
        }
    }

    /// What a part says where there's nothing to set.
    func note(_ part: TemplatePart) -> String? {
        self == .bedroom && part == .bedtime ? String(localized: "Each room’s own bedtime scene. Main and accent lights end here.") : nil
    }

    init(_ group: RoomTemplateGroup) {
        self = switch group {
        case .bedroom: .bedroom
        case .common: .common
        case .interior: .interior
        case .outside: .outside
        }
    }
}

/// What the page says about a room, as its rows were last worked out.
nonisolated struct TemplateLook: Equatable, Sendable {
    var page: TemplatePage
    var devices: Set<TemplateDevice>
    /// Match the Template looks at the room and finds nothing.
    var matches = false
}

nonisolated extension TemplateLook {
    /// A room whose rows aren't worked out: one that senses nobody, or as the app opens.
    init(_ room: RoomSnapshot, page: TemplatePage) {
        let kinds = Set((room.lights + room.air).map(\.kind))
        var devices = Set(TemplateDevice.allCases.filter { device in
            switch device {
            case .light: kinds.contains(.light)
            case .fan: kinds.contains(.fan)
            case .purifier: kinds.contains(.purifier)
            case .humidifier: kinds.contains(.humidifier)
            case .plug: kinds.contains(.outlet)
            case .shade, .lock, .garage, .door: false
            }
        })
        devices.formUnion(Self.fixtures(room))
        self.init(page: page, devices: devices)
    }

    static func fixtures(_ room: RoomSnapshot) -> Set<TemplateDevice> {
        var devices = Set(StandardRoom.locks(room).map { $0.isGarage ? TemplateDevice.garage : .lock })
        if !StandardRoom.shades(room).isEmpty { devices.insert(.shade) }
        if room.fixtures.contains(where: { $0.kind == .contact }) { devices.insert(.door) }
        return devices
    }
}

nonisolated extension StandardRoom {
    /// Nil for a room with only a lock, whose rows are Whole Home's.
    var look: TemplateLook? {
        guard !isOnlyLocks || isOutside else { return nil }
        var devices = TemplateLook.fixtures(room)
        // Not a Freezer or a Window.
        if doors.isEmpty { devices.remove(.door) }
        if !lights.isEmpty { devices.insert(.light) }
        if !fans.isEmpty { devices.insert(.fan) }
        if !targets(.purifier).isEmpty { devices.insert(.purifier) }
        if !targets(.humidifier).isEmpty { devices.insert(.humidifier) }
        if !targets(.outlet).isEmpty { devices.insert(.plug) }
        return TemplateLook(page: page, devices: devices, matches: matchesTemplate)
    }

    /// A difference someone chose to leave isn't a match.
    private var matchesTemplate: Bool {
        guard !isOutside, isBedroom || isInterior && !isSilent else { return false }
        let items = items, fans = fanChannels, own = ownLights(items)
        let isRead = isBedroom ? own.main != nil || own.accent != nil : items.contains { $0.isInUse && begins($0, true) && !litLights($0.draft, fans).isEmpty }
        return isRead && matchTemplate(StandardTweak(), items, dismissed: false) == nil && matchTemplate(StandardTweak(), items, dismissed: true) == nil
    }
}
