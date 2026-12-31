import Foundation

/// The player's changes that a device hasn't confirmed yet (21b): a play, pause or stop until it
/// reports the new state, and a dragged volume until it reports that level. The bridge client
/// drives it.
nonisolated struct MediaPlayerRequests: Equatable, Sendable {
    /// Play, pause or stop on its way, by device.
    private(set) var pending: [String: MediaCommand] = [:]
    /// Devices whose last command or volume failed, until the next one.
    private(set) var failed: Set<String> = []
    /// The volume asked for, by device.
    private(set) var volumes: [String: Int] = [:]

    /// False while the device still owes an answer to a play, pause or stop.
    mutating func begin(_ command: MediaCommand, on id: String) -> Bool {
        guard pending[id] == nil else { return false }
        failed.remove(id)
        // A skip has no state to wait for.
        if [.play, .pause, .stop].contains(command) { pending[id] = command }
        return true
    }

    mutating func hold(_ level: Int, on id: String) {
        failed.remove(id)
        volumes[id] = min(100, max(0, level))
    }

    /// `sending` while volume changes are still going out, when a report can be of an earlier one.
    mutating func reported(_ playback: MediaPlayback?, from id: String, sending: Bool) {
        if let command = pending[id], let playback, playback.isPlaying == (command == .play) { pending[id] = nil }
        if !sending, let wanted = volumes[id], let level = playback?.volume, abs(level - wanted) <= 2 { volumes[id] = nil }
    }

    /// The device went quiet: a play, pause or stop with no new state didn't work.
    mutating func expire(_ command: MediaCommand, on id: String) {
        guard pending[id] == command else { return }
        fail(id)
    }

    /// Back to the level the device reports.
    mutating func release(_ level: Int, on id: String) {
        if volumes[id] == level { volumes[id] = nil }
    }

    mutating func fail(_ id: String) {
        pending[id] = nil
        volumes[id] = nil
        failed.insert(id)
    }

    /// The next level to send after `sent`; nil once the newest has gone out.
    func unsent(on id: String, after sent: Int?) -> Int? {
        volumes[id].flatMap { $0 == sent ? nil : $0 }
    }

    /// The Mac went away.
    mutating func disconnect() {
        failed.formUnion(pending.keys)
        pending = [:]
        volumes = [:]
    }

    /// The slider with what was asked for in place of what's reported.
    func shown(_ volume: MediaVolume) -> MediaVolume {
        MediaVolume(targets: volume.targets.map { .init(id: $0.id, level: volumes[$0.id] ?? $0.level) })
    }
}

/// The open popover's picture (21b): asked for only while it's open, dropped when it closes, and
/// shown only for the item it belongs to.
nonisolated struct MediaArtworkRequests: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let id: String
        let key: String
    }

    struct Picture: Equatable, Sendable {
        let item: Item
        let data: Data
    }

    private(set) var picture: Picture?
    private(set) var wanted: Item?
    /// The popover that asked, so one that's closing doesn't drop the next one's.
    private var owner: UUID?
    private var retried = false

    /// True when the Mac should be asked.
    mutating func open(_ item: Item, for owner: UUID) -> Bool {
        self.owner = owner
        if wanted != item { retried = false }
        wanted = item
        return picture?.item != item
    }

    mutating func close(for owner: UUID) {
        guard self.owner == owner else { return }
        self = Self()
    }

    /// True when the picture wasn't ready and is worth one more try.
    mutating func received(id: String?, key: String?, data: Data?) -> Bool {
        guard let wanted, id == wanted.id, key == wanted.key else { return false }
        if let data {
            picture = Picture(item: wanted, data: data)
            return false
        }
        defer { retried = true }
        return !retried
    }

    /// The Mac went away; an open popover asks again when it's back.
    mutating func disconnect() {
        picture = nil
        retried = false
    }
}
