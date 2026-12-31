import Foundation

// F3.14 - Change Automations from Any Device: what this app made, known on each of a person's devices
// (A4 to A8). HomeKit gives every device its own IDs, so an automation's scene that one device noted as
// this app's looks like anyone's on another. What's shared is hashed names. Pure; `HomeKitStore` reads
// the home, and `UsageStore` keeps and sends it.

/// The automations this app made with their scenes, by hashed names: one record that every device can
/// change. Each pair keeps when it was last noted or taken away, and the latest of those stands.
nonisolated struct MadeAutomations: Codable, Equatable, Sendable {
    static let version = 1

    /// An automation's name and its scene's, as `UsageID` hashes them.
    struct Names: Codable, Hashable, Sendable {
        var automation: String
        var scene: String

        /// From the names themselves, which aren't kept.
        init(automation: String, scene: String) {
            (self.automation, self.scene) = (UsageID.automation(automation), UsageID.scene(scene))
        }

        fileprivate var key: String { "\(automation) \(scene)" }
    }

    struct Entry: Codable, Equatable, Sendable {
        /// When it was noted or taken away, in seconds since 1970. One that follows a rename is only just
        /// later than what it follows, so every device that sees the rename writes the same.
        var at: Int
        /// Renamed or deleted by this app. It stays, so an older copy can't bring the pair back.
        var isGone: Bool?

        var isLive: Bool { isGone != true }
    }

    var version = Self.version
    private(set) var entries: [String: Entry] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Written by another version")
        }
        entries = try fields.decode([String: Entry].self, forKey: .entries)
    }

    subscript(names: Names) -> Entry? {
        get { entries[names.key] }
        set { entries[names.key] = newValue }
    }

    func has(_ names: Names) -> Bool { self[names]?.isLive == true }

    /// The later of each pair's; the same whichever side asks. At the same moment, gone stands: a lock
    /// too many is better than a guess.
    func merged(with other: Self) -> Self {
        var result = self
        result.entries.merge(other.entries) { a, b in a.at == b.at ? (a.isLive ? b : a) : a.at > b.at ? a : b }
        return result
    }
}

/// What this device knows of it: the shared record, and which of its own automations each pair is about,
/// by this device's IDs, so a rename can be followed. The IDs stay on the device.
nonisolated struct MadeKeeper: Equatable, Sendable {
    /// One of the home's automations with the scenes it runs, as this device's HomeKit has them.
    struct HomeTrigger: Equatable, Sendable {
        struct Scene: Equatable, Sendable {
            var id: String
            var name: String
            /// Not one of Apple Home's own kinds: Good Night, or the actions Home keeps in an automation.
            var isUserDefined = true
        }

        var id: String
        var name: String
        var scenes: [Scene]
    }

    /// A scene an automation runs. Never one of Apple Home's own kinds (A5).
    struct HomeSet: Equatable, Sendable {
        var id: String
        var trigger: String
        var names: MadeAutomations.Names
        /// No other automation runs it, and this one runs nothing else. Only then can it be this app's; what's
        /// noted of it still goes with a rename or a delete when another runs it too.
        var isAlone = true
        /// It's the only one this automation runs, whoever else runs it (F3o).
        var isOnly = true
    }

    static func sets(of triggers: [HomeTrigger], names: (_ automation: String, _ scene: String) -> MadeAutomations.Names = MadeAutomations.Names.init) -> [HomeSet] {
        let counts = triggers.flatMap(\.scenes).reduce(into: [String: Int]()) { $0[$1.id, default: 0] += 1 }
        return triggers.flatMap { trigger in
            trigger.scenes.filter(\.isUserDefined).map { scene in
                HomeSet(id: scene.id, trigger: trigger.id, names: names(trigger.name, scene.name), isAlone: trigger.scenes.count == 1 && counts[scene.id] == 1, isOnly: trigger.scenes.count == 1)
            }
        }
    }

    struct Known: Codable, Equatable, Sendable {
        var trigger: String
        var names: MadeAutomations.Names
    }

    /// What's to be stored: only the pairs that changed, which merge into whatever came from iCloud since,
    /// and this device's own part as it is now.
    struct Change: Equatable, Sendable {
        var shared = MadeAutomations()
        var known: [String: Known]
        var attached: [String: String] = [:]
        var partners: [String: Known] = [:]
    }

    /// Nil until iCloud has answered, and while it has a newer version's: then no scene is another device's.
    private(set) var shared: MadeAutomations?
    /// By scene ID.
    private(set) var known: [String: Known] = [:]
    /// The automations this device made for a scene that was there, with that scene, by their IDs. It's
    /// someone's own, whatever a note by the same names says.
    private(set) var attached: [String: String] = [:]
    /// The second automation of the two that share a scene this app made, by scene ID (F3o). `known` has the first.
    private(set) var partners: [String: Known] = [:]

    init(shared: MadeAutomations? = nil, known: [String: Known] = [:], attached: [String: String] = [:], partners: [String: Known] = [:]) {
        (self.shared, self.known, self.attached, self.partners) = (shared, known, attached, partners)
    }

    /// The scenes this app made on any device: both names match one entry, and no other automation here
    /// has the same two (A5).
    func owned(_ sets: [HomeSet]) -> Set<String> {
        guard let shared else { return [] }
        let twins = Self.twins(sets)
        return Set(sets.filter { $0.isAlone && !isAttached($0) && !twins.contains($0.names) && shared.has($0.names) }.map(\.id))
    }

    /// The scenes exactly two automations run and nothing else with them, both noted as this app's with it, and
    /// those two (F3o). Whether they're a room's accent lights and its one at dusk is for `SharedScene` to say.
    func pairs(_ sets: [HomeSet], recorded: [String: String]) -> [String: [String]] {
        let twins = Self.twins(sets)
        func isNoted(_ set: HomeSet) -> Bool {
            guard !isAttached(set), !twins.contains(set.names) else { return false }
            return shared?.has(set.names) == true || recorded[set.id] == set.trigger || [known[set.id], partners[set.id]].contains { $0?.trigger == set.trigger }
        }
        return Dictionary(grouping: sets.filter { !$0.isAlone }, by: \.id).compactMapValues { both in
            both.count == 2 && both.allSatisfy { $0.isOnly && isNoted($0) } ? both.map(\.trigger) : nil
        }
    }

    /// Notes what this device made and hasn't said yet, and follows the ones that were renamed. One that
    /// isn't in the home says nothing: it may not have loaded (A6).
    /// `recorded`: the scenes this device made, with the automation each was made for.
    /// Nil when there's nothing new.
    mutating func follow(_ sets: [HomeSet], recorded: [String: String], at now: Date) -> Change? {
        guard shared != nil else { return nil }
        let before = self, twins = Self.twins(sets)
        var renamed: [(names: MadeAutomations.Names, at: Int)] = [], new: [MadeAutomations.Names] = []
        for set in sets {
            guard !isAttached(set) else {
                // A note of what had these names before, from a device that hadn't heard.
                if let entry = shared?[set.names], entry.isLive { shared?[set.names] = .init(at: entry.at + 1, isGone: true) }
                continue
            }
            // Another automation runs it too, and it was made for that one.
            let isSecond = known[set.id].map { holder in holder.trigger != set.trigger && sets.contains { $0.id == set.id && $0.trigger == holder.trigger } } ?? false
            // Unless this one is noted with it as well: then two share it (F3o).
            if isSecond, partners[set.id]?.trigger != set.trigger, twins.contains(set.names) || !has(set.names) { continue }
            let last = [known[set.id], partners[set.id]].lazy.compactMap(\.self).first { $0.trigger == set.trigger }
            let isOurs = recorded[set.id] == set.trigger || partners[set.id]?.trigger == set.trigger
            if let last, last.names != set.names {
                if let old = before.shared?[last.names], old.isLive || isOurs {
                    // Another device may have followed it already, and then the new names are there.
                    if old.isLive { shared?[last.names] = .init(at: old.at + 1, isGone: true) }
                    renamed.append((set.names, old.at + 1))
                } else if isOurs {
                    new.append(set.names)
                }
            } else if isOurs, last != nil || set.isAlone && !twins.contains(set.names) {
                // Gone, it was renamed or deleted elsewhere, which this device will see: only making one notes
                // it over that (`made`). Not there, it was never said, or it's another account.
                if before.shared?[set.names] == nil { new.append(set.names) }
            } else if last == nil, twins.contains(set.names) || !has(set.names) {
                // Not this app's.
                continue
            }
            if isSecond { partners[set.id] = Known(trigger: set.trigger, names: set.names) } else {
                known[set.id] = Known(trigger: set.trigger, names: set.names)
                if partners[set.id]?.trigger == set.trigger { partners[set.id] = nil }
            }
        }
        // Once every old name is gone, so two that swapped names don't take each other's place.
        for (names, at) in renamed where !has(names) { note(names, at) }
        for names in new where !has(names) { note(names, Self.seconds(now)) }
        return change(since: before)
    }

    /// This app just made these: new ones, whatever had their names before. Also while iCloud hasn't
    /// answered, for when it does.
    mutating func made(_ sets: [HomeSet], at now: Date) -> Change? {
        let before = self
        var said = MadeAutomations()
        for set in sets {
            known[set.id] = Known(trigger: set.trigger, names: set.names)
            said[set.names] = .init(at: later(than: set.names, now))
        }
        return say(said, since: before)
    }

    /// This app makes an automation for a scene that was there, before it runs it. A note of what had these
    /// names earlier doesn't make the scene this app's, also when it's still to come.
    mutating func attach(_ set: HomeSet, at now: Date) -> Change? {
        let before = self
        var said = MadeAutomations()
        attached[set.trigger] = set.id
        said[set.names] = .init(at: later(than: set.names, now), isGone: true)
        return say(said, since: before)
    }

    /// This app has a second automation run a scene it made for another (F3o). `first`: that one with it, which
    /// may only be known by its names so far. `leaving`: the scene the second one had, which is gone.
    mutating func share(_ set: HomeSet, with first: HomeSet, leaving: HomeSet? = nil, at now: Date) -> Change? {
        let before = self
        var said = MadeAutomations()
        if let leaving {
            known[leaving.id] = nil
            said[leaving.names] = .init(at: later(than: leaving.names, now), isGone: true)
        }
        // It may have got another name with this.
        if let last = known[set.id], last.trigger == first.trigger, last.names != first.names { said[last.names] = .init(at: later(than: last.names, now), isGone: true) }
        known[set.id] = Known(trigger: first.trigger, names: first.names)
        partners[set.id] = Known(trigger: set.trigger, names: set.names)
        for names in [first.names, set.names] { said[names] = .init(at: later(than: names, now)) }
        return say(said, since: before)
    }

    /// The second one has a scene of its own again.
    mutating func unshare(_ set: HomeSet, at now: Date) -> Change? {
        let before = self
        var said = MadeAutomations()
        let last = [known[set.id], partners[set.id]].compactMap(\.self).filter { $0.trigger == set.trigger }.map(\.names)
        for names in Set(last + [set.names]) where shared?[names]?.isGone != true { said[names] = .init(at: later(than: names, now), isGone: true) }
        if known[set.id]?.trigger == set.trigger { known[set.id] = partners[set.id].flatMap { $0.trigger == set.trigger ? nil : $0 } }
        partners[set.id] = nil
        return say(said, since: before)
    }

    /// This app deleted an automation: `sets` are those it ran, as they were before. Its names go, and the
    /// ones it was last known by, whether or not there's a note of them here: one may be still to come.
    mutating func removed(_ trigger: String, _ sets: [HomeSet], at now: Date) -> Change? {
        let before = self
        var said = MadeAutomations()
        for names in Set(sets.map(\.names) + (Array(known.values) + Array(partners.values)).filter { $0.trigger == trigger }.map(\.names)) where shared?[names]?.isGone != true {
            said[names] = .init(at: later(than: names, now), isGone: true)
        }
        // The scene is the other one's then, where two shared it (F3o).
        for (id, holder) in known where holder.trigger == trigger { known[id] = partners[id].flatMap { $0.trigger == trigger ? nil : $0 } }
        partners = partners.filter { $0.value.trigger != trigger && known[$0.key]?.trigger != $0.value.trigger }
        attached[trigger] = nil
        return say(said, since: before)
    }

    /// The later automations of a break run the scene of the first, which stays the one it's known by here
    /// (F3i). These say which of them this app made, renamed or took away, so that one that's left when the
    /// first is deleted somewhere else is still this app's.
    mutating func madeLaters(_ made: Set<MadeAutomations.Names>, gone: Set<MadeAutomations.Names>, at now: Date) -> Change? {
        guard !made.isEmpty || !gone.isEmpty else { return nil }
        let before = self
        var said = MadeAutomations()
        for names in gone.subtracting(made) where shared?[names]?.isGone != true { said[names] = .init(at: later(than: names, now), isGone: true) }
        for names in made where !has(names) { said[names] = .init(at: later(than: names, now)) }
        return say(said, since: before)
    }

    private func isAttached(_ set: HomeSet) -> Bool { attached[set.trigger] == set.id }

    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    /// Always later than what's there, whatever the clock says.
    private func later(than names: MadeAutomations.Names, _ at: Int) -> Int { max(at, shared?[names].map { $0.at + 1 } ?? .min) }
    private func later(than names: MadeAutomations.Names, _ now: Date) -> Int { later(than: names, Self.seconds(now)) }

    private mutating func note(_ names: MadeAutomations.Names, _ at: Int) {
        let at = later(than: names, at)
        shared?[names] = .init(at: at)
    }

    private func has(_ names: MadeAutomations.Names) -> Bool { shared?.has(names) == true }

    /// Something someone did here, which is kept though what's shared isn't known.
    private mutating func say(_ said: MadeAutomations, since before: MadeKeeper) -> Change? {
        shared = shared?.merged(with: said)
        guard self != before || !said.entries.isEmpty else { return nil }
        return Change(shared: said, known: known, attached: attached, partners: partners)
    }

    private func change(since before: MadeKeeper) -> Change? {
        guard self != before else { return nil }
        return Change(shared: shared?.changes(since: before.shared) ?? MadeAutomations(), known: known, attached: attached, partners: partners)
    }

    /// The names that more than one has: those can't be told apart, so they're nobody's.
    private static func twins(_ sets: [HomeSet]) -> Set<MadeAutomations.Names> {
        Set(sets.reduce(into: [MadeAutomations.Names: Int]()) { $0[$1.names, default: 0] += 1 }.filter { $0.value > 1 }.keys)
    }
}

nonisolated private extension MadeAutomations {
    func changes(since before: MadeAutomations?) -> MadeAutomations {
        var result = MadeAutomations()
        result.entries = entries.filter { before?.entries[$0.key] != $0.value }
        return result
    }
}
