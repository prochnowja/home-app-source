import CryptoKit
import Foundation

// P3 - Usage Recording, Round 2: the compact form that's stored and synced. Pure, with no I/O and
// no HomeKit, so it's tested with made-up times. The log (`UsageEvent`) stays as it was.

/// A short ID made from a longer one, so nothing readable (a UUID, a TV's hardware address) is
/// stored or synced: the first 8 bytes of its SHA-256.
nonisolated enum UsageID {
    /// A HomeKit service, accessory or room, from the recording Mac's own UUID for it.
    static func home(_ uuid: String) -> String { short("home|" + uuid.uppercased()) }
    /// A TV or speaker, from the media bridge's ID for it. Every device gets that ID from the same
    /// bridge, so it's the same everywhere and needs no key.
    static func media(_ id: String) -> String { short("media|" + id) }
    /// A scene, from its name (P3d): a scene's HomeKit ID differs between a person's devices, as a
    /// device's does, so each works out the same key from the name they both see.
    static func scene(_ name: String) -> String { short("scene|" + UsageServiceIdentity.normalized(name)) }
    /// A room, from its name, as a scene: for what every device can change (F23a). `home` is the Mac's own ID.
    static func room(_ name: String) -> String { short("room|" + UsageServiceIdentity.normalized(name)) }
    /// An automation, from its name, as a scene (F31).
    static func automation(_ name: String) -> String { short("automation|" + UsageServiceIdentity.normalized(name)) }
    /// What a part of an automation says, so it can be compared later without being kept.
    static func print(_ parts: [String]) -> String { short("print|" + parts.joined(separator: "\u{1F}")) }

    private static func short(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8)).prefix(8)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// One value held from `start` to `end`, in whole seconds since 1970. `end == start` is something
/// that lasted less than a second, kept so it still counts.
nonisolated struct UsagePiece: Equatable, Sendable {
    var start: Int
    var end: Int
    var value: Double
    /// It began with a change that was seen, not with the first value after a gap or a start, nor
    /// by carrying on from the block before.
    var changed: Bool
    /// The app that was playing, for an Apple TV.
    var app: String? = nil
}

/// Six hours of the whole home: every device's spans and 5-minute averages. A time no piece covers
/// wasn't recorded. Blocks count from 1970 in UTC, so a clock change or a move never splits one
/// differently.
nonisolated struct UsageBlock: Equatable, Sendable {
    static let seconds = 6 * 3600
    static let slot = 300
    static let slots = seconds / slot
    static let version = 1

    var index: Int
    /// The room each device was in.
    var rooms: [String: String] = [:]
    /// Device, then kind of value, then its pieces in order.
    var pieces: [String: [String: [UsagePiece]]] = [:]
    /// Device, then kind of value, then one average for every 5 minutes (nil: none).
    var averages: [String: [String: [Double?]]] = [:]
    /// Device, then how many seconds into the block it turned on, then the scene its room showed
    /// once it settled (P3d): `UsageID.scene`, or `noScene` when it was checked and none matched. A
    /// time with nothing here wasn't checked. It's left out when empty, so blocks from before it
    /// keep the same bytes and aren't sent again, and an app that doesn't know it skips it.
    var scenes: [String: [Int: String]] = [:]
    /// A scene's key, then how many seconds into the block it ran, in order (F23a): by HomeKit's own
    /// time, and apart from those, likely runs. Left out when empty, as `scenes` is.
    var runs: [String: [Int]] = [:]
    var likelyRuns: [String: [Int]] = [:]

    static let noScene = ""

    init(index: Int) { self.index = index }

    var start: Int { index * Self.seconds }
    var end: Int { start + Self.seconds }

    static func index(at second: Int) -> Int { Int((Double(second) / Double(seconds)).rounded(.down)) }
}

/// How a block is written: small whole numbers, then compressed. `[seconds since the last piece
/// ended, how long it lasted, value]` for each piece, where the value is in hundredths, doubled,
/// plus 1 when it began with a change.
nonisolated extension UsageBlock: Codable {
    private enum Key: String, CodingKey { case version = "v", index = "i", rooms = "r", pieces = "p", averages = "a", apps = "n", scenes = "s", runs = "x", likelyRuns = "y" }

    /// A playing app's value is its place in `apps`, after `playing`.
    private static let firstApp = 10

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        guard try fields.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Written by another version")
        }
        self.init(index: try fields.decode(Int.self, forKey: .index))
        rooms = try fields.decode([String: String].self, forKey: .rooms)
        scenes = try fields.decodeIfPresent([String: [Int: String]].self, forKey: .scenes) ?? [:]
        runs = try fields.decodeIfPresent([String: [Int]].self, forKey: .runs) ?? [:]
        likelyRuns = try fields.decodeIfPresent([String: [Int]].self, forKey: .likelyRuns) ?? [:]
        let apps = try fields.decodeIfPresent([String].self, forKey: .apps) ?? []
        let start = start
        pieces = try fields.decode([String: [String: [Int]]].self, forKey: .pieces).mapValues { values in
            Dictionary(uniqueKeysWithValues: values.map { what, numbers in
                var at = start
                let pieces = stride(from: 0, to: numbers.count - 2, by: 3).map { i in
                    let from = at + numbers[i]
                    at = from + numbers[i + 1]
                    let code = numbers[i + 2]
                    var piece = UsagePiece(start: from, end: at, value: Double(code >> 1) / 100, changed: code & 1 == 1)
                    if what == UsageWhat.playing, Int(piece.value) >= Self.firstApp {
                        let app = Int(piece.value) - Self.firstApp
                        piece.app = apps.indices.contains(app) ? apps[app] : nil
                        piece.value = UsageWhat.isPlaying
                    }
                    return piece
                }
                return (what, pieces)
            })
        }
        averages = try fields.decode([String: [String: [Int?]]].self, forKey: .averages).mapValues { values in
            Dictionary(uniqueKeysWithValues: values.map { what, numbers in
                var last = 0
                return (what, numbers.map { change in
                    guard let change else { return nil }
                    last += change
                    return Double(last) / 10
                })
            })
        }
    }

    func encode(to encoder: any Encoder) throws {
        let apps = Set(pieces.values.flatMap(\.values).joined().compactMap(\.app)).sorted()
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(Self.version, forKey: .version)
        try fields.encode(index, forKey: .index)
        try fields.encode(rooms, forKey: .rooms)
        if !apps.isEmpty { try fields.encode(apps, forKey: .apps) }
        if !scenes.isEmpty { try fields.encode(scenes, forKey: .scenes) }
        if !runs.isEmpty { try fields.encode(runs, forKey: .runs) }
        if !likelyRuns.isEmpty { try fields.encode(likelyRuns, forKey: .likelyRuns) }
        let start = start
        try fields.encode(pieces.mapValues { values in
            values.mapValues { pieces in
                var at = start
                return pieces.flatMap { piece in
                    let value = piece.app.flatMap(apps.firstIndex(of:)).map { Double($0 + Self.firstApp) } ?? piece.value
                    defer { at = piece.end }
                    return [piece.start - at, piece.end - piece.start, Int((value * 100).rounded()) * 2 + (piece.changed ? 1 : 0)]
                }
            }
        }, forKey: .pieces)
        try fields.encode(averages.mapValues { values in
            values.mapValues { averages in
                var last = 0
                return averages.map { average -> Int? in
                    guard let average else { return nil }
                    let value = Int((average * 10).rounded())
                    defer { last = value }
                    return value - last
                }
            }
        }, forKey: .averages)
    }
}

/// How anything stored or synced is written: JSON with sorted keys, so the same content is always
/// the same bytes, then compressed.
nonisolated enum UsagePayload {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try (try encoder.encode(value) as NSData).compressed(using: .lzma) as Data
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: (data as NSData).decompressed(using: .lzma) as Data)
    }
}

/// The kinds of value (`UsageNames`' short names) the usage pages read, and what counts as on.
nonisolated enum UsageWhat {
    static let playing = "playing"
    static let isIdle = 0.0, isPaused = 1.0, isPlaying = 2.0

    /// Left out of what's stored and synced: a light's color, child locks and mutes, which no page
    /// or suggestion uses, and services that aren't devices of their own ("other"). The log keeps them.
    static func isKept(_ what: String, device: String?) -> Bool {
        device != "other" && !["hue", "saturation", "colorTemperature", "adaptiveLighting", "childLock", "mute"].contains(what)
    }

    /// The things a device can be doing that are timed and counted. Heating and cooling are apart.
    enum Activity: String, Codable, CaseIterable, Sendable {
        case on, playing, open, unlocked, heating, cooling, misting, occupied

        /// Whether `value` of this kind of value means it; nil when that kind says nothing about it.
        func isOn(_ what: String, _ value: Double) -> Bool? {
            switch (self, what) {
            case (.on, "power"), (.on, "active"): value != 0
            case (.playing, UsageWhat.playing): value == UsageWhat.isPlaying
            // HomeKit's `CurrentMediaState`: 0 playing, 1 paused, 2 stopped, 3 unknown and up.
            case (.playing, "mediaState"): value <= 2 ? value == 0 : nil
            // A contact sensor's 1 is "not detected": open. A door's 1 is closed, and 2 to 4 are moving or stopped.
            case (.open, "contact"): value == 1
            case (.open, "door"): value != 1
            case (.open, "position"): value > 0
            // 0 unlocked, 1 locked, 2 jammed, 3 unknown.
            case (.unlocked, "lock"): value <= 1 ? value == 0 : nil
            case (.heating, "heatingCooling"): value == 1
            case (.cooling, "heatingCooling"): value == 2
            case (.misting, "humidifierActivity"): value == 2
            case (.occupied, "occupancy"), (.occupied, "motion"): value != 0
            default: nil
            }
        }

        var whats: [String] {
            switch self {
            case .on: ["power", "active"]
            case .playing: [UsageWhat.playing, "mediaState"]
            case .open: ["contact", "door", "position"]
            case .unlocked: ["lock"]
            case .heating, .cooling: ["heatingCooling"]
            case .misting: ["humidifierActivity"]
            case .occupied: ["occupancy", "motion"]
            }
        }
    }

    /// Levels in percent: a light's brightness, a fan's speed, a shade's position.
    static let levels = ["brightness", "speed", "position"]
}
