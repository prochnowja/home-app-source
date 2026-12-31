import Foundation

// F3i - A Break as Two Automations: the order in which the automations of one are made, changed and taken
// away, and what's taken back when HomeKit refuses a step (Z7 to Z9). The home is behind a protocol, so all
// of it is tested on a made-up one that refuses at each step.

/// HomeKit's automations as the writer needs them, by ID.
protocol BreakPartsHome: AnyObject {
    /// Nil once it's gone.
    func name(of id: String) -> String?
    func isOn(_ id: String) -> Bool
    /// The first of these names HomeKit takes.
    func rename(_ id: String, to names: [String]) async throws
    /// Whether it reads as this save wants it.
    func has(_ part: BreakPartsWriter.Piece, _ id: String) -> Bool
    /// As this save wants it, or as it was.
    func set(_ part: BreakPartsWriter.Piece, _ id: String, back: Bool) async throws
    func turn(_ id: String, on: Bool) async throws
    /// Makes the one for a part, off and without its scene, then gives it that.
    func make(_ part: Int) async throws
    func giveScene(_ part: Int) async throws
    /// What it was made as, also when HomeKit said it wasn't.
    func made(_ part: Int) -> String?
    func remove(_ id: String) async throws
    /// Makes one that was taken away again, off and without its scene, then gives it that.
    func addAgain(_ id: String) async throws
    func giveSceneAgain(_ id: String) async throws
    /// The ID it has now: its own while it's there, else the one it was made again as.
    func now(_ id: String) -> String?
    /// Writes the scene that all of them run, once.
    func writeScene(in journal: SaveJournal) async throws
    /// When it runs a scene, on or off: none without one, or once it's gone.
    func minutes(_ id: String) -> Set<Int>
    /// Whether all of them read as the one automation they are.
    func isWhole() -> Bool
}

struct BreakPartsWriter {
    enum Piece: CaseIterable, Sendable { case start, ends, days, conditions }

    struct Part: Equatable, Sendable {
        /// Nil for one to be made.
        var id: String?
        /// The first of these it can have.
        var names: [String]
        var was: SuggestionHours?
        var hours: SuggestionHours?
        /// What's different about one there is.
        var changes: Set<Piece> = []

        /// It runs at a time when it didn't.
        var grows: Bool { !Self.minutes(hours).isSubset(of: Self.minutes(was)) }
        var isAnyTimeNew: Bool { Self.minutes(hours) != Self.minutes(was) }
        static func minutes(_ hours: SuggestionHours?) -> Set<Int> { hours?.minutes ?? SuggestionHours.allDay }
    }

    /// One as it was before anything was written.
    private struct Was {
        var id: String
        var name: String
        var minutes: Set<Int>
        var isOn: Bool

        init(_ id: String, _ home: any BreakPartsHome) {
            (self.id, name, minutes, isOn) = (id, home.name(of: id) ?? "", home.minutes(id), home.isOn(id))
        }

        /// It runs whenever it did, or whenever it did at these times.
        func isBack(_ home: any BreakPartsHome, at times: Set<Int> = SuggestionHours.allDay) -> Bool {
            guard let now = home.now(id) else { return false }
            return home.minutes(now).isSuperset(of: minutes.intersection(times)) && (!isOn || home.isOn(now))
        }
    }

    /// Why something isn't taken back: another one that has to run first doesn't.
    struct StillNeeded: LocalizedError { var errorDescription: String? { String(localized: "it still runs for another part") } }
    struct Apart: LocalizedError { var errorDescription: String? { String(localized: "it doesn’t read as asked") } }

    let home: any BreakPartsHome
    /// The first's first.
    var parts: [Part]
    /// Later ones there are that no part takes.
    var removed: [String] = []
    var enable: Bool
    var wasOn: Bool

    /// Hours grow before any shrink, and a new part runs before the one it takes over from stops: so there's
    /// no stretch without its automation, and none in a break but while it's added.
    func run(in journal: SaveJournal) async throws {
        let there = parts.compactMap { part in part.id.map { (id: $0, part: part) } }
        let were = (there.map(\.id) + removed).map { Was($0, home) }
        /// Asked before an undo that takes hours away from one that's on: whatever ran at those hours before has
        /// to run then again, and each one that was taken away has to be back, or a stretch would go without its
        /// automation. `kept`: the hours it still has after.
        func release(_ id: String, to kept: Set<Int>) throws {
            guard home.isOn(id) else { return }
            let losing = home.minutes(id).subtracting(kept)
            let isFree = were.filter { $0.id != id }.allSatisfy { was in
                removed.contains(was.id) ? was.isBack(home) : !was.isOn || was.isBack(home, at: losing)
            }
            guard isFree else { throw StillNeeded() }
        }
        // The later ones first, so that the first can take a name one of them had.
        for (id, part) in there.reversed() {
            guard let old = home.name(of: id), let name = part.names.first, name != old else { continue }
            try await journal.run(String(localized: "rename it"), isDone: { home.name(of: id).map { $0 != old } ?? false }) { try await home.rename(id, to: part.names) } undo: {
                try await home.rename(id, to: [old])
            }
        }
        func change(_ piece: Piece, _ id: String, growsFrom was: Set<Int>? = nil) async throws {
            let label = switch piece {
            case .start: String(localized: "change what starts it")
            case .ends: String(localized: "change Turn Off After")
            case .days: String(localized: "change its days")
            case .conditions: String(localized: "change its conditions")
            }
            try await journal.run(label, isDone: { home.has(piece, id) }) { try await home.set(piece, id, back: false) } undo: {
                if let was { try release(id, to: was) }
                try await home.set(piece, id, back: true)
            }
        }
        for piece in [Piece.start, .ends, .days] {
            for (id, part) in there where part.changes.contains(piece) { try await change(piece, id) }
        }
        try await home.writeScene(in: journal)
        for (id, part) in there where part.changes.contains(.conditions) && (part.grows || !part.isAnyTimeNew) {
            try await change(.conditions, id, growsFrom: part.grows ? Part.minutes(part.was) : nil)
            try await check(id, part, in: journal)
        }
        for (index, part) in parts.enumerated() where part.id == nil {
            let name = part.names.first ?? ""
            try await journal.run(String(localized: "make \(name)"), isDone: { home.made(index) != nil }) { try await home.make(index) } undo: {
                guard let id = home.made(index) else { return }
                try release(id, to: [])
                try await home.remove(id)
            }
            // It goes with the automation.
            try await journal.run(String(localized: "give \(name) its scene")) { try await home.giveScene(index) } undo: {}
            if enable { try await turn(home.made(index), on: true, in: journal, release) }
            try await check(home.made(index), part, isOn: enable, in: journal)
        }
        // One that someone turned off in Home stays so, unless it's to take over from one that's on.
        if enable, removed.contains(where: home.isOn) { for (id, _) in there { try await turn(id, on: true, in: journal, release) } }
        for (id, part) in there where part.changes.contains(.conditions) && !part.grows && part.isAnyTimeNew { try await change(.conditions, id) }
        if enable != wasOn { for (id, _) in there { try await turn(id, on: enable, in: journal, release) } }
        for was in were where removed.contains(was.id) { try await Self.remove(was, home, in: journal) }
        try await journal.run(String(localized: "keep its parts together")) { if !home.isWhole() { throw Apart() } } undo: {}
    }

    /// Asked before another part stops or goes: HomeKit can say yes and not have done it, and then nothing
    /// would run at those times.
    private func check(_ id: String?, _ part: Part, isOn: Bool = false, in journal: SaveJournal) async throws {
        try await journal.run(String(localized: "change its conditions")) {
            guard let id, home.minutes(id) == Part.minutes(part.hours), !isOn || home.isOn(id) else { throw Apart() }
        } undo: {}
    }

    private func turn(_ id: String?, on: Bool, in journal: SaveJournal, _ release: @escaping (String, Set<Int>) throws -> Void) async throws {
        guard let id else { throw CocoaError(.featureUnsupported) }
        try await Self.turn(id, on, home, in: journal, release)
    }

    private static func turn(_ id: String, _ on: Bool, _ home: any BreakPartsHome, in journal: SaveJournal, _ release: @escaping (String, Set<Int>) throws -> Void = { _, _ in }) async throws {
        guard home.isOn(id) != on else { return }
        try await journal.run(on ? String(localized: "turn it on") : String(localized: "turn it off"), isDone: { home.isOn(id) == on }) { try await home.turn(id, on: on) } undo: {
            if on { try release(id, []) }
            try await home.turn(id, on: !on)
        }
    }

    private static func remove(_ was: Was, _ home: any BreakPartsHome, in journal: SaveJournal) async throws {
        let id = was.id
        var isGone = false
        try await journal.run(String(localized: "take away \(was.name)"), isDone: { isGone }) {
            do { try await home.remove(id) } catch {
                // HomeKit can say no and have done it.
                guard home.name(of: id) == nil else { throw error }
            }
            isGone = true
        } undo: {
            try await putBack(was, home)
            isGone = false
        }
    }

    /// Makes one again that was taken away. HomeKit can say no and have done it, or yes and not have, so each
    /// step goes by what the home reads. Nothing is done twice: it may never have gone.
    private static func putBack(_ was: Was, _ home: any BreakPartsHome) async throws {
        func step(_ isDone: () -> Bool, _ change: () async throws -> Void) async throws {
            guard !isDone() else { return }
            do { try await change() } catch { guard isDone() else { throw error } }
        }
        try await step({ home.now(was.id) != nil }) { try await home.addAgain(was.id) }
        guard let now = home.now(was.id) else { throw Apart() }
        try await step({ home.minutes(now).isSuperset(of: was.minutes) }) { try await home.giveSceneAgain(was.id) }
        try await step({ !was.isOn || home.isOn(now) }) { try await home.turn(now, on: true) }
        guard was.isBack(home) else { throw Apart() }
    }

    // MARK: All of them at once

    /// On or off, all of them or none (Z7). False when one was refused.
    static func turnAll(_ ids: [String], on: Bool, in home: any BreakPartsHome) async -> Bool {
        let journal = SaveJournal()
        do {
            for id in ids { try await turn(id, on, home, in: journal) }
            return true
        } catch {
            _ = await journal.rollBack()
            return false
        }
    }

    /// Takes all of them away, the first last: that's the one everything knows it by, and what went before it
    /// can be made again. Nil when they're gone, else why not and what's missing.
    static func removeAll(_ ids: [String], in home: any BreakPartsHome) async -> String? {
        let journal = SaveJournal()
        let were = ids.map { Was($0, home) }
        do {
            for was in were.dropFirst().reversed() { try await remove(was, home, in: journal) }
            guard ids.dropFirst().allSatisfy({ home.name(of: $0) == nil }) else { throw Apart() }
            if let first = ids.first { try await home.remove(first) }
            return nil
        } catch {
            // It's gone after all, and the others with it.
            if let first = ids.first, home.name(of: first) == nil { return error.localizedDescription }
            guard await !journal.rollBack() else { return error.localizedDescription }
            let first = were.first?.name ?? ""
            return String(localized: "\(error.localizedDescription), and part of it is gone: \(first) may not run after its break. Check it in the Home app.")
        }
    }
}
