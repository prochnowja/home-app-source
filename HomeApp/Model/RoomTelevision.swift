import Foundation
import Observation

// 21e - TV Squircle Update: what a television in Apple Home says about itself, and which of its inputs is
// the Apple TV.

/// A television in Apple Home, by the service with its power.
nonisolated struct RoomTelevision: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// HomeKit's own word, which stays true for a television that's fully off, so only an automation goes by it.
    var reachable: Bool
    /// Its power as last read; nil when it hasn't said.
    var power: Bool? = nil
    /// Whether it answered when it was last asked (T10): one that's fully off can leave "on" behind.
    var answers = true
    var canSwitch = false
    /// Every input it lists, by its number, hidden ones too.
    var inputs: [TelevisionInput] = []
    /// The current input's number as last read.
    var inputID: Int? = nil
    var canPickInput = false

    var responds: Bool { reachable && answers && power != nil }
    var isOn: Bool { responds && power == true }

    /// The input it's on; nil when it's off, or doesn't say.
    var input: TelevisionInput? { isOn ? inputs.first { $0.id == inputID } : nil }

    /// What the Input menu lists (T6): the inputs that are set up and not hidden, and always the current one.
    var listedInputs: [TelevisionInput] { inputs.filter { $0.isShown || $0.id == inputID } }

    /// An input's name, with its port where two have the same one ("Apple TV · HDMI 2").
    func title(of input: TelevisionInput) -> String {
        guard let port = input.port, port != input.name, listedInputs.filter({ $0.name == input.name }).count > 1 else { return input.name }
        return "\(input.name) · \(port)"
    }

    /// Whether an input's name says it's the Apple TV, so nobody has to choose it (T5).
    var namesAppleTV: Bool { listedInputs.contains(where: \.saysAppleTV) }

    /// Whether `input` is the Apple TV: its name says so, or, where no name does, it was chosen.
    func isAppleTV(_ input: TelevisionInput, chosen: Int?) -> Bool { namesAppleTV ? input.saysAppleTV : input.id == chosen }

    /// With what was just asked for in place of what's reported.
    func asking(power: Bool?, input: Int?) -> RoomTelevision {
        var asked = self
        if let power { asked.power = power }
        if let input { asked.inputID = input }
        return asked
    }
}

nonisolated struct TelevisionInput: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case homeScreen, tuner, hdmi, airPlay, app, other }

    /// The number the television knows it by.
    var id: Int
    var name: String
    /// The input's own name where it was renamed ("HDMI 2").
    var port: String? = nil
    var kind: Kind
    /// Set up, and not hidden on the television.
    var isShown = true

    private var letters: String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// An app of that name on the television isn't the box.
    var saysAppleTV: Bool { kind != .app && letters.contains("appletv") }

    /// Only a name that can't be anything else: an "HDMI Switch" is a box of ports.
    var isConsole: Bool {
        if ["playstation", "xbox", "nintendo", "console", "steamdeck"].contains(where: letters.contains) { return true }
        if ["switch", "switch2"].contains(letters) { return true }
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        return letters.wholeMatch(of: /ps[1-5]/) != nil || words.contains { $0 == "wii" || $0.wholeMatch(of: /ps[1-5]/) != nil }
    }

    /// Its symbol on the screen (T4), except on the Apple TV's.
    var symbol: String {
        if isConsole { return "gamecontroller.fill" }
        return switch kind {
        case .homeScreen: "house.fill"
        case .tuner: "antenna.radiowaves.left.and.right"
        case .airPlay: "airplay.video"
        case .app: "square.grid.2x2.fill"
        case .hdmi, .other: "cable.connector"
        }
    }

    /// "HDMI2" as people write it.
    static func port(_ name: String) -> String {
        guard let match = name.wholeMatch(of: /(?i)(hdmi|av)(\d+)/) else { return name }
        return "\(match.1) \(match.2)"
    }
}

/// A change asked of a television.
nonisolated enum TelevisionChange: Equatable, Sendable {
    case power(Bool)
    case input(Int)
}

/// Which televisions answer (T10), by their service. One is silent until it says its power: an input or a
/// name can still arrive from one that can't be asked whether it's on.
nonisolated struct TelevisionAnswers: Equatable, Sendable {
    private var heard: [UUID: Date] = [:]

    func answers(_ id: UUID) -> Bool { heard[id] != nil }

    mutating func heard(_ id: UUID, isPower: Bool, at date: Date) {
        if isPower { heard[id] = date }
    }

    /// The connection to it was lost, so what it said before doesn't count when it comes back.
    mutating func lost(_ id: UUID) { heard[id] = nil }

    /// A power read asked for at `asked` failed or got nothing back. Anything heard since then counts more.
    mutating func silent(_ id: UUID, asked: Date) {
        if let last = heard[id], last <= asked { heard[id] = nil }
    }
}

/// One change at a time (T6, T7): shown as asked until the television answers, and back where it was if it refuses.
@MainActor
@Observable
final class TelevisionRequest {
    private(set) var asked = MediaPopoverState.Asked()

    /// Whether it took the change.
    @discardableResult
    func change(_ change: TelevisionChange, of id: String, in store: any HomeStore) async -> Bool {
        guard !asked.pending else { return false }
        switch change {
        case .power(let on): asked = .init(power: on)
        case .input(let input): asked = .init(input: input)
        }
        let succeeded = await store.setTelevision(id, change)
        asked = .init(failed: !succeeded)
        return succeeded
    }
}

/// The Apple TV's input on a television whose names don't say (T5), chosen in the Input menu and kept on this
/// device, like the icons.
@MainActor
@Observable
final class TelevisionInputChoices {
    static let shared = TelevisionInputChoices()
    static let choicesKey = "televisionAppleTVInputs"

    private(set) var choices: [String: Int]
    /// nil keeps choices in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        choices = (defaults?.dictionary(forKey: Self.choicesKey) as? [String: Int]) ?? [:]
    }

    func set(_ input: Int, for televisionID: String) {
        guard choices[televisionID] != input else { return }
        choices[televisionID] = input
        defaults?.set(choices, forKey: Self.choicesKey)
    }
}
