import Foundation

/// One line of the media bridge's log (`Tools/MediaBridge`, `UsageLog`).
nonisolated struct UsageMediaLine: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case start, heartbeat, change }

    var kind: Kind
    var at: Date
    var device: String?
    var state: String?
    var app: String?
}

/// The blocks being worked on, and which of them changed.
nonisolated struct UsageBlocks {
    private(set) var loaded: [Int: UsageBlock] = [:]
    private(set) var changed: Set<Int> = []
    /// Stored, but it can't be read: nothing is written over it.
    private(set) var unreadable: Set<Int> = []

    enum Stored { case none, block(UsageBlock), unreadable }
    /// A block stored before, for one that isn't loaded yet.
    private let stored: (Int) -> Stored
    /// The oldest block written before these.
    private let oldest: Int?

    init(oldest: Int? = nil, stored: @escaping (Int) -> Stored = { _ in .none }) {
        self.oldest = oldest
        self.stored = stored
    }

    mutating func block(_ index: Int) -> UsageBlock {
        if let block = loaded[index] { return block }
        var block = UsageBlock(index: index)
        switch stored(index) {
        case .none: break
        case .block(let found): block = found
        case .unreadable: unreadable.insert(index)
        }
        loaded[index] = block
        return block
    }

    private mutating func change(_ index: Int, _ edit: (inout UsageBlock) -> Void) {
        _ = block(index)
        guard !unreadable.contains(index) else { return }
        edit(&loaded[index]!)
        changed.insert(index)
    }

    /// Adds a value from `from` to `to`, split where one block ends and the next begins, and joined
    /// to the piece before it when that's the same value carrying on.
    mutating func append(_ device: String, _ what: String, from: Int, to: Int, value: Double, changed: Bool, app: String?) {
        guard to >= from else { return }
        var from = from, changed = changed
        repeat {
            let index = UsageBlock.index(at: from)
            let end = min(to, (index + 1) * UsageBlock.seconds)
            change(index) { block in
                var pieces = block.pieces[device]?[what] ?? []
                if !changed, let last = pieces.last, last.end == from, last.value == value, last.app == app {
                    pieces[pieces.count - 1].end = end
                } else {
                    pieces.append(UsagePiece(start: from, end: end, value: value, changed: changed, app: app))
                }
                block.pieces[device, default: [:]][what] = pieces
            }
            from = end
            changed = false
        } while from < to
    }

    /// Takes back everything after `second`: it turned out not to have been recorded.
    mutating func cut(_ device: String, _ what: String, after second: Int, writtenTo: Int) {
        guard second < writtenTo else { return }
        for index in UsageBlock.index(at: second)...UsageBlock.index(at: writtenTo) {
            guard let pieces = block(index).pieces[device]?[what], pieces.contains(where: { $0.end > second }) else { continue }
            change(index) { block in
                block.pieces[device]?[what] = pieces.compactMap { piece in
                    guard piece.start <= second else { return nil }
                    var piece = piece
                    piece.end = min(piece.end, second)
                    return piece
                }
            }
        }
    }

    mutating func setAverage(_ device: String, _ what: String, at second: Int, _ value: Double) {
        let index = UsageBlock.index(at: second)
        change(index) { block in
            var averages = block.averages[device]?[what] ?? Array(repeating: nil, count: UsageBlock.slots)
            averages[(second - block.start) / UsageBlock.slot] = value
            block.averages[device, default: [:]][what] = averages
        }
    }

    mutating func setRoom(_ room: String, of device: String, at second: Int) {
        let index = UsageBlock.index(at: second)
        guard block(index).rooms[device] != room else { return }
        change(index) { $0.rooms[device] = room }
    }

    /// The scene the room showed when a device turned on at `second` (P3d).
    mutating func setScene(_ scene: String, of device: String, at second: Int) {
        change(UsageBlock.index(at: second)) { $0.scenes[device, default: [:]][second - $0.start] = scene }
    }

    /// A run of a scene (F23a), each once. A likely one gives way to HomeKit's own time for it,
    /// whichever comes first. One from before anything was recorded is left out: its block would
    /// say recording began then.
    mutating func addRun(_ scene: String, at second: Int, isLikely: Bool) {
        let index = UsageBlock.index(at: second)
        guard let first = [oldest, changed.min()].compactMap(\.self).min(), index >= first else { return }
        let near = UsageBlock.index(at: second - UsageSceneRun.same)...UsageBlock.index(at: second + UsageSceneRun.same)
        func close(_ block: UsageBlock, _ runs: [Int]?) -> [Int] { (runs ?? []).filter { abs(block.start + $0 - second) <= UsageSceneRun.same } }
        for other in near {
            let block = block(other), likely = close(block, block.likelyRuns[scene])
            if isLikely {
                guard likely.isEmpty, close(block, block.runs[scene]).isEmpty else { return }
            } else if !likely.isEmpty {
                change(other) { block in
                    block.likelyRuns[scene]?.removeAll { likely.contains($0) }
                    if block.likelyRuns[scene]?.isEmpty == true { block.likelyRuns[scene] = nil }
                }
            }
        }
        let field = isLikely ? \UsageBlock.likelyRuns : \UsageBlock.runs, at = second - block(index).start
        guard block(index)[keyPath: field][scene]?.contains(at) != true else { return }
        change(index) { $0[keyPath: field][scene] = (($0[keyPath: field][scene] ?? []) + [at]).sorted() }
    }
}

/// Turns log lines into spans, 5-minute averages and gaps (P3). The live recorder and the import of
/// older logs both go through this, line by line in the order they were written. It's saved with the
/// blocks after each pass, so the next one carries on where it stopped.
nonisolated struct UsageCompactor: Codable, Equatable, Sendable {
    struct Channel: Hashable, Codable, Sendable {
        var device: String
        var what: String
    }

    /// A value that's still held.
    private struct Open: Codable, Equatable {
        var accessory: String?
        var room: String?
        var value: Double
        var app: String?
        /// It's in the blocks up to here.
        var written: Int
    }

    private struct Samples: Codable, Equatable {
        var second: Int
        var count: Int
        var sum: Double
    }

    private var home: [Channel: Open] = [:]
    private var media: [Channel: Open] = [:]
    private var samples: [Channel: Samples] = [:]
    /// The last moment each log is known to have been recording. A device's gap and an average don't
    /// move the home's: they can be written after a pause, before the line that says there was one.
    private(set) var homeThrough: Date?
    private(set) var mediaThrough: Date?

    /// Longer than this between two of the bridge's lines and the time between wasn't recorded: it
    /// writes at least every 5 minutes.
    static let silence: TimeInterval = 10 * 60
    /// The same for the home's log, by the recorder's own rule for a late mark. The second is for
    /// times rounded in the log.
    static let homeSilence = UsageLogic.interval + UsageLogic.slack + 1

    // MARK: Home App's own log

    mutating func add(_ event: UsageEvent, to blocks: inout UsageBlocks) {
        // Before anything else: these don't say the log was recording either (P3g).
        guard !event.kind.isCheck else { return }
        // First, as it can take back more of that device's time than the silence below does.
        // Its second line (with `to`) says nothing new: its next value follows.
        if event.kind == .gap, event.to == nil, let from = event.from, let accessory = event.accessory.map(UsageID.home) {
            Self.close(&home, at: Self.second(from), in: &blocks) { $0.accessory == accessory }
        }
        let isHomeGap = event.kind == .gap && event.accessory == nil
        if let through = homeThrough, !isHomeGap, event.at.timeIntervalSince(through) > Self.homeSilence {
            Self.close(&home, at: Self.second(through), in: &blocks)
        }
        switch event.kind {
        case .heartbeat, .confirmed, .reread, .hub:
            break
        case .scene:
            guard let scene = event.scene, let on = event.after else { break }
            if let service = event.service {
                blocks.setScene(scene, of: UsageID.home(service), at: Self.second(on))
            } else if event.what == UsageEvent.ran || event.what == UsageEvent.likelyRan, on <= event.at,
                      event.at.timeIntervalSince(on) <= UsageSceneRun.oldest {
                blocks.addRun(scene, at: Self.second(on), isLikely: event.what == UsageEvent.likelyRan)
            }
        case .gap:
            guard isHomeGap, let from = event.from else { return }
            // The home's own gap ends every device's too: after a crash, a device's gap has no line
            // for its end. Each value is known again from its next line. It starts at the last
            // 5-minute mark, but a change logged after that was seen.
            Self.close(&home, at: Self.second(max(from, homeThrough ?? from)), in: &blocks)
        case .average:
            // Written when its 5 minutes are over, or later still, so `from` says when it's about.
            guard let channel = Self.channel(event), let from = event.from, let value = event.new else { return }
            average(channel, at: Self.second(from), value: value, count: event.samples ?? 1, room: event.room.map(UsageID.home), in: &blocks)
            return
        case .baseline, .change:
            guard let channel = Self.channel(event), let new = event.new else { break }
            // As it's stored, so a value read back is still the same one.
            let value = (new * 100).rounded() / 100
            let at = Self.second(event.at)
            if home[channel] != nil {
                // Only a re-read found it, so it changed somewhere between the last read and this
                // one: that time isn't claimed for either value.
                let last = event.kind == .baseline ? homeThrough : event.how == .reread ? event.after : nil
                Self.close(&home, at: min(at, last.map(Self.second) ?? at), in: &blocks) { _ in true } only: { $0 == channel }
            }
            home[channel] = Self.open(channel, at: at, value: value, app: nil, changed: event.kind == .change,
                                      accessory: event.accessory.map(UsageID.home), room: event.room.map(UsageID.home), in: &blocks)
        }
        homeThrough = max(homeThrough ?? event.at, event.at)
    }

    private static func channel(_ event: UsageEvent) -> Channel? {
        guard let service = event.service, let what = event.what, UsageWhat.isKept(what, device: event.device) else { return nil }
        return Channel(device: UsageID.home(service), what: what)
    }

    /// Two averages for the same 5 minutes (it stopped and started within them) become one.
    private mutating func average(_ channel: Channel, at second: Int, value: Double, count: Int, room: String?, in blocks: inout UsageBlocks) {
        let second = second / UsageBlock.slot * UsageBlock.slot
        var total = Samples(second: second, count: count, sum: value * Double(count))
        if let before = samples[channel], before.second == second {
            total.count += before.count
            total.sum += before.sum
        }
        samples[channel] = total
        blocks.setAverage(channel.device, channel.what, at: second, (total.sum / Double(max(total.count, 1)) * 10).rounded() / 10)
        if let room { blocks.setRoom(room, of: channel.device, at: second) }
    }

    // MARK: The media bridge's log

    mutating func add(_ line: UsageMediaLine, to blocks: inout UsageBlocks) {
        if let through = mediaThrough {
            if line.kind == .start {
                // Between its last line and this start nothing was recorded, and every device's
                // state comes again.
                Self.close(&media, at: Self.second(through), in: &blocks)
            } else if line.at.timeIntervalSince(through) > Self.silence {
                // The Mac slept: the bridge kept each state, and carries on from here.
                for (channel, state) in media {
                    Self.close(&media, at: Self.second(through), in: &blocks) { _ in true } only: { $0 == channel }
                    media[channel] = Self.open(channel, at: Self.second(line.at), value: state.value, app: state.app, changed: false,
                                               accessory: nil, room: nil, in: &blocks)
                }
            }
        }
        if line.kind == .change, let device = line.device {
            let channel = Channel(device: UsageID.media(device), what: UsageWhat.playing)
            let wasKnown = media[channel] != nil
            Self.close(&media, at: Self.second(line.at), in: &blocks) { _ in true } only: { $0 == channel }
            // "notRecorded" and "unavailable" say nothing about whether it's playing.
            let value: Double? = switch line.state {
            case "idle": UsageWhat.isIdle
            case "paused": UsageWhat.isPaused
            case "playing": UsageWhat.isPlaying
            default: nil
            }
            if let value {
                media[channel] = Self.open(channel, at: Self.second(line.at), value: value,
                                           app: value == UsageWhat.isPlaying ? line.app : nil,
                                           changed: wasKnown, accessory: nil, room: nil, in: &blocks)
            }
        }
        mediaThrough = max(mediaThrough ?? line.at, line.at)
    }

    // MARK: Spans

    /// Brings every value that's still held up to the last moment its log was recording, never to now.
    mutating func extend(in blocks: inout UsageBlocks) {
        if let homeThrough { Self.extend(&home, to: Self.second(homeThrough), in: &blocks) }
        if let mediaThrough { Self.extend(&media, to: Self.second(mediaThrough), in: &blocks) }
    }

    private static func extend(_ values: inout [Channel: Open], to second: Int, in blocks: inout UsageBlocks) {
        for (channel, open) in values where open.written < second {
            write(open, channel, to: second, in: &blocks)
            values[channel]?.written = second
        }
    }

    private static func write(_ open: Open, _ channel: Channel, to second: Int, in blocks: inout UsageBlocks) {
        let first = UsageBlock.index(at: open.written)
        blocks.append(channel.device, channel.what, from: open.written, to: second, value: open.value, changed: false, app: open.app)
        guard let room = open.room else { return }
        for index in first...UsageBlock.index(at: second) { blocks.setRoom(room, of: channel.device, at: index * UsageBlock.seconds) }
    }

    private static func open(_ channel: Channel, at second: Int, value: Double, app: String?, changed: Bool, accessory: String?,
                             room: String?, in blocks: inout UsageBlocks) -> Open {
        // Written at once, so one that lasts under a second still counts.
        blocks.append(channel.device, channel.what, from: second, to: second, value: value, changed: changed, app: app)
        if let room { blocks.setRoom(room, of: channel.device, at: second) }
        return Open(accessory: accessory, room: room, value: value, app: app, written: second)
    }

    private static func close(_ values: inout [Channel: Open], at second: Int, in blocks: inout UsageBlocks,
                              where matches: (Open) -> Bool = { _ in true }, only: (Channel) -> Bool = { _ in true }) {
        for (channel, open) in values where only(channel) && matches(open) {
            if open.written < second {
                write(open, channel, to: second, in: &blocks)
            } else {
                blocks.cut(channel.device, channel.what, after: second, writtenTo: open.written)
            }
            values[channel] = nil
        }
    }

    private static func second(_ date: Date) -> Int { Int(date.timeIntervalSince1970.rounded(.down)) }
}
