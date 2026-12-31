import Foundation

/// The usage log on disk (P3): one JSON event per line, one file per day, in a folder only this
/// Mac's user can read.
nonisolated struct UsageLogFile {
    struct WriteFailed: Error {}

    let directory: URL
    var calendar = Calendar.current

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // An existing folder keeps its old permissions through the call above.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    func url(for date: Date) -> URL {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return directory.appending(path: String(format: "events-%04d-%02d-%02d.jsonl", day.year ?? 0, day.month ?? 0, day.day ?? 0))
    }

    /// Adds the events to the file of the day each was written.
    func append(_ events: [UsageEvent]) throws {
        for (url, events) in Dictionary(grouping: events, by: { url(for: $0.at) }) {
            var data = Data()
            for event in events { data += try Self.encoder.encode(event) + Data("\n".utf8) }
            try append(data, to: url)
        }
    }

    private func append(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { throw WriteFailed() }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // A crash can leave half a line; the next event starts on its own line.
        let end = try file.seekToEnd()
        if end > 0 {
            try file.seek(toOffset: end - 1)
            if try file.read(upToCount: 1) != Data("\n".utf8) { try file.write(contentsOf: Data("\n".utf8)) }
        }
        try file.write(contentsOf: data)
    }

    /// Held while recording, so two copies of the app never log the same change twice. Nil when
    /// another copy has it; closing it, or the app ending, lets go.
    func lock() -> FileHandle? {
        let descriptor = open(directory.appending(path: ".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// The events of one day; a line cut short by a crash is left out.
    func events(on date: Date) -> [UsageEvent] { Self.events(at: url(for: date)) }

    private static func events(at url: URL) -> [UsageEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(UsageEvent.self, from: $0) }
    }

    /// When the last event was written, from the newest file that has one. Not a re-read's line or the
    /// hub's (P3g): time that wasn't recorded starts where it always has.
    func lastSeen() -> Date? {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let days = files.filter { $0.lastPathComponent.hasPrefix("events-") && $0.pathExtension == "jsonl" }
        for url in days.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            if let last = Self.events(at: url).filter({ !$0.kind.isCheck }).map(\.at).max() { return last }
        }
        return nil
    }

    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(style))
        }
        return encoder
    }

    /// The media bridge's log writes its times the same way.
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try style.parse(try decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }
}
