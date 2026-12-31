import Foundation
import Observation

/// What was changed in the room templates (F3.38, E11): a file on this device beside the rooms' choices, left out of
/// backups like them, and the same changes on this person's other devices through `UsageSync`. Nothing in it names a
/// room or a device.
@Observable
final class RoomTemplateStore {
    static var defaultFile: URL { .applicationSupportDirectory.appending(path: "StandardSet/templates.json") }

    private(set) var now = RoomTemplates()
    /// Passes a change made here on. `HomeAppApp` sets it.
    @ObservationIgnored var changed: () -> Void = {}

    @ObservationIgnored private let file: URL?
    /// A newer version of the app wrote the file, so it's left as it is.
    @ObservationIgnored private var isNewer = false

    /// Nil keeps nothing: the sample home's, and the tests'.
    init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do { now = try JSONDecoder().decode(RoomTemplates.self, from: data) } catch { isNewer = (try? JSONDecoder().decode(Version.self, from: data)).map { $0.version > RoomTemplates.current } ?? false }
    }

    private struct Version: Decodable { var version: Int }

    func set(_ page: TemplatePage, _ rule: TemplateRule, _ value: TemplateValue, to new: Int?, at date: Date = .now) { change { $0.set(page, rule, value, to: new, at: date) } }
    func set(_ page: TemplatePage, _ rule: TemplateRule, isOn: Bool, at date: Date = .now) { change { $0.set(page, rule, isOn: isOn, at: date) } }
    func reset(_ page: TemplatePage, at date: Date = .now) { change { $0.reset(page, at: date) } }

    private func change(_ change: (inout RoomTemplates) -> Void) {
        let before = now
        change(&now)
        guard now != before else { return }
        save()
        changed()
    }

    /// Every device's changes together, as iCloud has them. One made here meanwhile stays.
    func take(_ all: RoomTemplates) {
        let merged = now.merged(with: all)
        guard merged != now else { return }
        now = merged
        save()
    }

    private func save() {
        guard let file, !isNewer else { return }
        do {
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(now).write(to: file, options: .atomic)
        } catch { Log.debug("templates: couldn't save them") }
    }
}
