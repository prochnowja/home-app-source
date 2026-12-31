import Foundation
import Observation

// F61 - Group Rooms by Template or Area: the Rooms page's sections by template, and which one a room is in.

/// What the Rooms page groups its rooms by (G1), kept on this device.
nonisolated enum RoomGrouping: String, CaseIterable, Identifiable, Sendable {
    case area, template

    static let key = "roomsGrouping"

    var id: Self { self }
    var name: String {
        switch self {
        case .area: String(localized: "Area")
        case .template: String(localized: "Template")
        }
    }

    /// Whether a saved place is this grouping's: each keeps its own order (G6), in the same models, apart by the key.
    func owns(_ areaKey: String) -> Bool { (RoomTemplateGroup(areaID: areaKey) != nil) == (self == .template) }
}

/// The four templates, in the page's order (G2). It only says where a room's card goes (G5): its suggestions
/// go by `StandardRoom`.
nonisolated enum RoomTemplateGroup: String, CaseIterable, Identifiable, Sendable {
    case bedroom, common, interior, outside

    private static let prefix = "template:"

    var id: Self { self }
    /// Its key where an area has its zone's ID, which is a UUID, so the two are never the same.
    var areaID: String { Self.prefix + rawValue }

    init?(areaID: String) {
        guard areaID.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(areaID.dropFirst(Self.prefix.count)))
    }

    var name: String {
        switch self {
        case .bedroom: String(localized: "Bedrooms")
        case .common: String(localized: "Common Areas")
        case .interior: String(localized: "Interior Rooms")
        case .outside: String(localized: "Outside and Garage")
        }
    }

    // MARK: Automatic (G3)

    /// Names that say a room is outdoors, which HomeKit doesn't.
    private static let outsideWords: Set<String> = [
        "backyard", "balcony", "courtyard", "deck", "driveway", "garage", "garden", "outdoor", "outdoors", "outside",
        "patio", "porch", "terrace", "yard",
    ]

    /// The first that fits. `hasBridgeTV`: it has a TV that isn't in Apple Home. With a single light such a room is an
    /// interior one, as for Match the Template (F3.30, I1).
    static func automatic(for room: RoomSnapshot, hasBedtime: Bool, hasBridgeTV: Bool, lightCount: () -> Int) -> Self {
        let words = Set(room.name.lowercased().split { !$0.isLetter }.map(String.init))
        if hasBedtime || words.contains("bedroom") { return .bedroom }
        if room.fixtures.contains(where: { $0.kind == .garageDoor }) || !words.isDisjoint(with: outsideWords) { return .outside }
        if !room.televisions.isEmpty { return .common }
        guard hasBridgeTV || room.media.contains(where: { $0.kind == .television }) else { return .interior }
        return lightCount() == 1 ? .interior : .common
    }

    /// Every room once (G2), in Home's order, and no section without rooms.
    static func sections(rooms: [RoomSnapshot], group: (RoomSnapshot) -> Self) -> [RoomArea.Section] {
        let members = Dictionary(grouping: rooms, by: group)
        return allCases.compactMap { template in
            members[template].map { rooms in
                RoomArea.Section(area: RoomArea(id: template.areaID, name: template.name, roomIDs: Set(rooms.map(\.id))), rooms: rooms)
            }
        }
    }
}

/// The templates someone chose by hand (G4), and the bedrooms as last known. Both stay on this device, whose
/// HomeKit IDs no other device has.
@MainActor
@Observable
final class RoomTemplateChoices {
    private static let chosenKey = "roomTemplateChoices", bedroomsKey = "roomTemplateBedrooms"

    /// Nil keeps nothing: the sample home's.
    @ObservationIgnored private let defaults: UserDefaults?
    private(set) var chosen: [String: RoomTemplateGroup] = [:]
    /// The rooms with a bedtime scene the last time that was known, so their cards don't move as the app opens.
    private(set) var bedrooms: Set<String> = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults else { return }
        chosen = (defaults.dictionary(forKey: Self.chosenKey) as? [String: String] ?? [:]).compactMapValues(RoomTemplateGroup.init(rawValue:))
        bedrooms = Set(defaults.stringArray(forKey: Self.bedroomsKey) ?? [])
    }

    /// Nil is Automatic.
    func choose(_ template: RoomTemplateGroup?, for roomID: String) {
        guard chosen[roomID] != template else { return }
        chosen[roomID] = template
        defaults?.set(chosen.mapValues(\.rawValue), forKey: Self.chosenKey)
    }

    func keep(bedrooms rooms: Set<String>) {
        guard bedrooms != rooms else { return }
        bedrooms = rooms
        defaults?.set(rooms.sorted(), forKey: Self.bedroomsKey)
    }
}
