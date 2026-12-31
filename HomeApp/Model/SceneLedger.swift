import Foundation

// A scene that's renamed (F3c, N4). What syncs and what's recorded goes by a scene's hashed name,
// since HomeKit gives each device its own IDs. This device knows a rename by the ID: the same scene
// with another name than before, whether it was renamed here or in the Home app. So it keeps, for each
// scene's ID, the hashed names it had and when. No name is kept, and nothing of it leaves the device.

nonisolated struct SceneLedger: Codable, Equatable, Sendable {
    /// One name a scene had, by its key, in seconds since 1970. A rename is only noticed at the next
    /// look, so the last stretch of one name and the first of the next are the same.
    struct Name: Codable, Equatable, Sendable {
        var key: String
        /// It didn't have it before this; nil where that isn't known, for what was there at the first look.
        var from: Int?
        /// The last look that found it.
        var seen: Int
        /// It didn't have it after this; nil while it has it.
        var to: Int?

        func covers(_ at: Int) -> Bool { (from ?? .min) <= at && at <= (to ?? .max) }
    }

    /// Which scene a choice is about, once that's certain, by the key and time it was made with. `names`
    /// are those the scene had on this device since then, the present one last.
    struct Meaning: Codable, Equatable, Sendable {
        var key: String
        var at: Int
        var scene: String
        var names: [String]
    }

    /// The choice this device last found in a place, and since when. `isFirst`: the one that was there
    /// when it first looked, which nothing had moved without saying so.
    private struct Noted: Codable, Equatable, Sendable {
        var key: String
        var at: Int
        var since: Int
        var isFirst: Bool
    }

    /// A room's Bedtime or Good Morning scene, as it's kept (`UsageBedtimes`).
    struct Tag: Hashable, Sendable {
        var room: String
        var role: UsageBedtimes.Role
        var key: String
        var at: Int
        /// See `UsageBedtimes.Choice.names`.
        var names: [String]?

        fileprivate var slot: String { "\(role.rawValue) \(room)" }
        /// The names it went through, from the one it was chosen by.
        var trail: [String] { names.flatMap { $0.isEmpty ? nil : $0 } ?? [key] }
        /// When it was chosen: each move since is one later.
        var madeAt: Int { at - (trail.count - 1) }
    }

    /// iCloud and HomeKit bring a rename and the choice that follows it each in its own time, hours
    /// apart at worst. So whose name it was is only settled once the names stayed this long.
    static let settling = 24 * 3600
    /// Runs older than this are never read again.
    static let kept = 120 * 24 * 3600

    private(set) var scenes: [String: [Name]] = [:]
    /// The last look at names that were certain to be the present ones.
    private var lookedAt: Int?
    private var meanings: [String: Meaning] = [:]
    private var noted: [String: Noted] = [:]

    // MARK: The names there are

    /// The home's scenes now, once it has loaded. True when a name changed, came or went.
    /// `isConfirmed`: the app was open long enough for HomeKit to say so. Until then the names may be
    /// from before the app was last put away, so an unchanged one says nothing about today.
    @discardableResult
    mutating func look(_ now: [(id: String, key: String)], at date: Date, isConfirmed: Bool = true) -> Bool {
        guard !now.isEmpty else { return false }
        let at = max(Int(date.timeIntervalSince1970), lookedAt ?? .min)
        // Another home, or this one's IDs were made again: what's known is about none of these.
        if !scenes.isEmpty, !now.contains(where: { scenes[$0.id] != nil }) { self = SceneLedger() }
        let before = lookedAt
        var hasChanged = false
        for (id, key) in now {
            guard var names = scenes[id], let last = names.indices.last else {
                scenes[id] = [Name(key: key, from: before, seen: isConfirmed ? at : before ?? 0)]
                hasChanged = true
                continue
            }
            if names[last].key == key {
                if names[last].to != nil { hasChanged = true }
                names[last].to = nil
                if isConfirmed { names[last].seen = at }
            } else {
                names[last].to = at
                names.append(Name(key: key, from: names[last].seen, seen: isConfirmed ? at : names[last].seen))
                hasChanged = true
            }
            scenes[id] = names
        }
        let ids = Set(now.map(\.id))
        for (id, names) in scenes where !ids.contains(id) && names.last?.to == nil {
            scenes[id]?[names.count - 1].to = at
            hasChanged = true
        }
        for (id, names) in scenes {
            let recent = names.filter { ($0.to ?? .max) > at - Self.kept }
            if recent.count != names.count { scenes[id] = recent.isEmpty ? nil : recent }
        }
        for (slot, meaning) in meanings {
            if let key = current(meaning.scene), key != meaning.names.last { meanings[slot]?.names.append(key) }
        }
        if isConfirmed { lookedAt = at }
        return hasChanged
    }

    private func current(_ id: String) -> String? { scenes[id]?.last.flatMap { $0.to == nil ? $0.key : nil } }

    // MARK: A room's choices follow their scene

    /// A choice made here, for this very scene.
    mutating func means(_ tag: Tag, _ scene: String) {
        meanings[tag.slot] = Meaning(key: tag.trail[0], at: tag.madeAt, scene: scene, names: tag.trail)
    }

    /// Whether a scene never had another name here, and no other scene had this one. Then the name
    /// says which scene it is on every device, even one that hasn't heard of the latest renames.
    func isOnlys(_ id: String, _ key: String) -> Bool {
        scenes.allSatisfy { other, names in other == id ? names.allSatisfy { $0.key == key } : !names.contains { $0.key == key } }
    }

    /// About to be renamed here by someone who sees it by this name: the choices of that name are this
    /// scene's, unless something says otherwise.
    mutating func willRename(_ id: String, _ key: String, _ tags: [Tag], at date: Date) {
        for tag in tags {
            note(tag, date)
            if tag.key == key, meaning(of: tag) == nil, canGoByName(tag), onlyHolder(of: key)?.id == id { means(tag, id) }
        }
    }

    /// The choices to change: to their scene's new name, or, with nil, taken away because the scene is
    /// gone and another one has its name now. One that can't be told for certain is left alone.
    ///
    /// Only a scene this device knows the choice is about moves it, and only when this device saw the
    /// scene go through every name the choice did and on to another. One that hears of the renames
    /// later than of the choice isn't ahead of it, so it waits.
    mutating func follow(_ tags: [Tag], at date: Date) -> [Tag: String?] {
        var moves: [Tag: String?] = [:]
        for tag in tags {
            note(tag, date)
            if meaning(of: tag) == nil { bind(tag) }
            guard let meaning = meaning(of: tag) else { continue }
            if let key = current(meaning.scene) {
                if key != tag.key, Self.passes(meaning.names.dropLast(), through: tag.trail) { moves[tag] = .some(key) }
            } else if meaning.names.last == tag.key, scenes.contains(where: { $0.key != meaning.scene && current($0.key) == tag.key }) {
                moves[tag] = .some(nil)
            }
        }
        return moves
    }

    private func meaning(of tag: Tag) -> Meaning? {
        meanings[tag.slot].flatMap { $0.key == tag.trail[0] && $0.at == tag.madeAt ? $0 : nil }
    }

    /// Whether these names have those among them, in that order.
    private static func passes(_ names: some Sequence<String>, through trail: [String]) -> Bool {
        var left = trail[...]
        for name in names where name == left.first { left.removeFirst() }
        return left.isEmpty
    }

    private mutating func note(_ tag: Tag, _ date: Date) {
        let old = noted[tag.slot]
        guard old?.key != tag.trail[0] || old?.at != tag.madeAt else { return }
        noted[tag.slot] = Noted(key: tag.trail[0], at: tag.madeAt, since: Int(date.timeIntervalSince1970), isFirst: old == nil)
    }

    /// Whether a choice made elsewhere can be told by its name at all: the device it was made on says
    /// so, or it's from before devices said anything. Not one that was moved, nor one an older version
    /// of the app wrote since, which may have dropped that it was moved.
    private func canGoByName(_ tag: Tag) -> Bool {
        guard let names = tag.names else { return noted[tag.slot]?.isFirst == true }
        return names.count == 1
    }

    /// The one scene that ever had a name here.
    private func onlyHolder(of key: String) -> (id: String, names: [Name])? {
        let had = scenes.filter { $0.value.contains { $0.key == key } }
        return had.count == 1 ? had.first.map { (id: $0.key, names: $0.value) } : nil
    }

    /// Settles which scene a choice made elsewhere is about, by its name, once the names stayed the
    /// same for long enough and only one scene ever had it.
    private mutating func bind(_ tag: Tag) {
        guard canGoByName(tag), let (id, names) = onlyHolder(of: tag.key), let index = names.lastIndex(where: { $0.key == tag.key }), let lookedAt,
              let since = noted[tag.slot]?.since, tag.at <= names[index].to ?? .max, lookedAt >= max(since, names[index].to ?? .min) + Self.settling else { return }
        means(tag, id)
        meanings[tag.slot]?.names = names[index...].map(\.key)
    }

    // MARK: Its runs

    /// A scene's recorded runs under every name it had, each once. `recorded` gives those of a key.
    /// A run at a time when another scene may have had the name is left out: it could be either's.
    func runs(of id: String, key: String, _ recorded: (String) -> [UsageSceneRun]) -> [UsageSceneRun] {
        guard let names = scenes[id], names.last?.key == key else { return recorded(key) }
        var found: [Int: UsageSceneRun] = [:]
        for name in names {
            for run in recorded(name.key) where name.covers(run.at) && !isAnothers(run, name.key, besides: id, recorded) {
                if found[run.at]?.isLikely ?? true { found[run.at] = run }
            }
        }
        let timed = found.values.filter { !$0.isLikely }
        // As with one name: a likely run beside one HomeKit has a time for is that one.
        return found.values.filter { run in !run.isLikely || !timed.contains { abs($0.at - run.at) <= UsageSceneRun.same } }.sorted { $0.at < $1.at }
    }

    private func isAnothers(_ run: UsageSceneRun, _ key: String, besides id: String, _ recorded: (String) -> [UsageSceneRun]) -> Bool {
        scenes.contains { other, names in
            guard other != id, names.contains(where: { $0.key == key }) else { return false }
            if names.contains(where: { $0.key == key && $0.covers(run.at) }) { return true }
            // The Mac notes a renamed scene's last run again under its new name, so the same run is
            // there under the name it had.
            return names.contains { $0.key != key && $0.covers(run.at) && recorded($0.key).contains { $0.at == run.at } }
        }
    }
}
