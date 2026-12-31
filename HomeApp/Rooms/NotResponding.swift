import SwiftUI
import UIKit

// P3g - Not Responding on Rooms: a warning icon
// with a count beside the cameras and •••, only while something isn't responding, and its list.

/// What Not Responding shows. Rooms reads only `entry`, which seldom changes, so the page isn't drawn
/// again for a device that stops responding.
@Observable @MainActor final class NotRespondingModel {
    private(set) var entry = QuietEntry.none
    private(set) var listed: [QuietDevice] = []
    private(set) var dismissed: [QuietDevice] = []
    private(set) var recorder: RecorderStatus?

    @ObservationIgnored private var devices: QuietDevices
    @ObservationIgnored private var quiet: [QuietDevice] = []
    @ObservationIgnored private let defaults: UserDefaults?
    /// When Rooms last asked iCloud, whatever came of it.
    @ObservationIgnored private var asked: Date?
    @ObservationIgnored private var background: Task<Void, Never>?
    static let key = "dismissedAlerts"

    /// `defaults` is where Dismissed Alerts is kept, on this device only; nil for the sample home.
    init(wait: TimeInterval = 60, defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let saved = (defaults?.dictionary(forKey: Self.key) as? [String: Double]) ?? [:]
        let kept = Dictionary(uniqueKeysWithValues: saved.compactMap { id, time in UUID(uuidString: id).map { ($0, time) } })
        devices = QuietDevices(wait: wait, dismissed: Set(kept.keys),
                               responding: kept.filter { $0.value > 0 }.mapValues(Date.init(timeIntervalSinceReferenceDate:)))
    }

    /// The sample home has no minute to wait and saves nothing.
    static func forRooms() -> NotRespondingModel {
        #if DEBUG
        if let sample = SampleNotResponding.state {
            let model = NotRespondingModel(wait: 0, defaults: nil)
            (0..<sample.dismissedCount).forEach { model.dismiss(SampleNotResponding.id($0)) }
            return model
        }
        #endif
        return NotRespondingModel()
    }

    func look(_ quiet: [QuietDevice], at now: Date = .now) {
        self.quiet = quiet
        change { $0.look(quiet, at: now) }
    }

    /// Looks again as minutes end, until the home changes or Rooms goes.
    func watch(_ quiet: [QuietDevice]) async {
        look(quiet)
        while !Task.isCancelled, let next = devices.nextChange(after: .now) {
            guard (try? await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow + 0.05)))) != nil else { return }
            look(quiet)
        }
    }

    func pause() { devices.pause() }

    /// Its own task, so it also notices while a room is open over Rooms. `asks`: this device gets the
    /// recorder's state from iCloud.
    func followBackground(asks: Bool) {
        guard background == nil else { return }
        background = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification).map({ _ in () }) {
                self?.pause()
                if asks { self?.forgetRecorder() }
            }
        }
    }

    /// What was wrong with it may not be when the app comes back (P3e).
    func forgetRecorder() { if recorder?.isTrouble == true { setRecorder(.behind) } }

    func dismiss(_ id: UUID) { change { $0.dismiss(id, among: quiet) } }
    func putBack(_ id: UUID) { change { $0.putBack(id, among: quiet) } }

    func setRecorder(_ status: RecorderStatus?) {
        if recorder != status { recorder = status }
        update()
    }

    private func change(_ edit: (inout QuietDevices) -> Void) {
        let before = devices
        edit(&devices)
        if devices.dismissed != before.dismissed || devices.responding != before.responding { save() }
        if listed != devices.listed { listed = devices.listed }
        if dismissed != devices.dismissedNow { dismissed = devices.dismissedNow }
        update()
    }

    /// Each one with when it was first seen responding again, or 0.
    private func save() {
        defaults?.set(Dictionary(uniqueKeysWithValues: devices.dismissed.map { ($0.uuidString, devices.responding[$0]?.timeIntervalSinceReferenceDate ?? 0) }),
                      forKey: Self.key)
    }

    private func update() {
        let now = QuietEntry.make(listed: listed.count, dismissed: dismissed.count, recorder: recorder)
        if entry != now { entry = now }
    }

    /// Whether it's time for Rooms to ask iCloud: never more often than every 5 minutes, also when it fails.
    func isDue(_ fetch: UsageFetch?, now: Date = .now) -> Bool {
        guard fetch?.isDue(now) == true, asked.map({ now.timeIntervalSince($0) >= UsageFetch.interval }) ?? true else { return false }
        asked = now
        return true
    }
}

/// Keeps the model current while Rooms shows. It draws nothing.
struct NotRespondingWatch: View {
    let model: NotRespondingModel
    let quiet: [QuietDevice]
    /// Whether the home has loaded.
    let isLoaded: Bool
    let isActive: Bool
    let queue: RoomRowsQueue

    @Environment(UsageLibrary.self) private var library: UsageLibrary?

    private struct Look: Equatable {
        var quiet: [QuietDevice]
        var isOn: Bool
    }

    private struct RecorderLook: Equatable {
        var revision: Int?
        var fetch: UsageFetch?
    }

    var body: some View {
        // Asking waits for the library to know the app is in front, or the answer wouldn't count (P3e).
        let asks = isActive && library?.isInFront != false
        Color.clear
            .accessibilityHidden(true)
            .task(id: Look(quiet: quiet, isOn: isLoaded && isActive)) {
                if isLoaded, isActive { await model.watch(quiet) }
            }
            .task(id: asks) { if asks { await followRecorder() } }
            .task(id: RecorderLook(revision: library?.revision, fetch: library?.fetch)) { await readRecorder() }
            .task { model.followBackground(asks: library?.fetch != nil) }
    }

    private func readRecorder() async {
        #if DEBUG
        if let sample = SampleNotResponding.state { return model.setRecorder(sample.recorder) }
        #endif
        guard let library else { return }
        let status = await library.recorderStatus()
        if !Task.isCancelled { model.setRecorder(status) }
    }

    /// Asks iCloud when it's due, and once a minute looks at how long ago the recorder was seen.
    private func followRecorder() async {
        while !Task.isCancelled {
            while queue.isScrolling { guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return } }
            if let library, model.isDue(library.fetch) {
                // Its own task: leaving Rooms isn't a failure.
                Task { await library.refresh() }
            }
            await readRecorder()
            guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
        }
    }
}

// MARK: The icon

/// Its own toolbar item, there only while something isn't responding.
struct NotRespondingButton: View {
    let model: NotRespondingModel
    let open: (QuietDevice) -> Void

    @State private var isOpen = false

    var body: some View {
        let count = model.listed.count
        Button { isOpen = true } label: {
            // Drawn here, not a `Label` with `.badge`: the toolbar's badge is always red, which in this app
            // means more than a warning, and it keeps only the symbol of a label.
            ZStack(alignment: .topTrailing) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warningBar)
                if count > 0 { NotRespondingBadge(count: count).offset(x: count > 9 ? 13 : 10, y: -9) }
            }
        }
        .accessibilityLabel("Not Responding")
        .accessibilityValue(count == 0 ? Text("Recorder") : count == 1 ? Text("1 device") : Text("\(count) devices"))
        .popover(isPresented: $isOpen) {
            NotRespondingList(model: model) { device in
                isOpen = false
                open(device)
            }
        }
        #if DEBUG
        .task {
            guard SampleNotResponding.opens(.list) else { return }
            try? await Task.sleep(for: .seconds(1))
            isOpen = true
        }
        #endif
    }
}

private struct NotRespondingBadge: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.warningBadgeInk)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Theme.warningBadge, in: Capsule())
            .accessibilityHidden(true)
    }
}

// MARK: The list

struct NotRespondingList: View {
    static let width: CGFloat = 340

    let model: NotRespondingModel
    let open: (QuietDevice) -> Void

    @State private var showsDismissed = false

    var body: some View {
        if showsDismissed, !model.dismissed.isEmpty {
            DismissedAlertsPage(model: model, back: { showsDismissed = false }, open: open)
        } else {
            QuietPopover {
                Text("Not Responding").font(.headline).accessibilityAddTraits(.isHeader)
                if let recorder = model.recorder {
                    RecorderRow(status: recorder)
                    if !model.listed.isEmpty { QuietDivider() }
                }
                QuietDeviceRows(devices: model.listed, action: .dismiss, act: model.dismiss, open: open)
                if !model.dismissed.isEmpty {
                    QuietDivider()
                    DismissedAlertsRow(count: model.dismissed.count) { showsDismissed = true }
                }
            }
            #if DEBUG
            .task { if SampleNotResponding.opens(.dismissed) { showsDismissed = true } }
            #endif
            // Emptied while it was open, it starts from the list the next time.
            .onAppear { if model.dismissed.isEmpty { showsDismissed = false } }
        }
    }
}

/// The devices moved out of the list, each with a button to put it back.
struct DismissedAlertsPage: View {
    let model: NotRespondingModel
    /// Nil when opened from the ••• menu.
    var back: (() -> Void)?
    let open: (QuietDevice) -> Void

    var body: some View {
        QuietPopover {
            if let back {
                DevicePageHeader(title: "Dismissed Alerts", back: back)
            } else {
                Text("Dismissed Alerts").font(.headline).accessibilityAddTraits(.isHeader)
            }
            QuietDeviceRows(devices: model.dismissed, action: .putBack, act: model.putBack, open: open)
        }
    }
}

private struct QuietPopover<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) { content }
                .popoverContent(width: typeSize.isAccessibilitySize ? 420 : NotRespondingList.width)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationCompactAdaptation(.popover)
    }
}

private struct QuietDivider: View {
    var body: some View { Theme.rowDivider.frame(height: 0.5).accessibilityHidden(true) }
}

private struct QuietIcon: View {
    let symbol: String
    let isWarning: Bool
    @ScaledMetric(relativeTo: .body) private var side = 34.0

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: min(side, 52) * 0.47, weight: .medium))
            .foregroundStyle(isWarning ? Theme.warning : .secondary)
            .frame(width: min(side, 52), height: min(side, 52))
            .background(isWarning ? Theme.warningBackground : Theme.off, in: RoomShortcutShape())
            .accessibilityHidden(true)
    }
}

/// To the devices that were moved out of the list.
private struct DismissedAlertsRow: View {
    let count: Int
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // The largest text needs the room.
                if !typeSize.isAccessibilitySize { QuietIcon(symbol: "bell.slash", isWarning: false) }
                Text("Dismissed Alerts").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(count.formatted()).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismissed Alerts")
        .accessibilityValue(count.formatted())
    }
}

/// The Mac that records, which sees the home for itself.
private struct RecorderRow: View {
    let status: RecorderStatus
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 0))
        HStack(spacing: 12) {
            QuietIcon(symbol: "macmini", isWarning: status.isTrouble)
            layout {
                Text("Recorder")
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Text(status.text())
                    .font(.subheadline.weight(status.isTrouble ? .semibold : .regular))
                    .foregroundStyle(status.isTrouble ? Theme.warning : .secondary)
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct QuietDeviceRows: View {
    enum Action { case dismiss, putBack }

    let devices: [QuietDevice]
    let action: Action
    let act: (UUID) -> Void
    let open: (QuietDevice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(QuietDevices.groups(devices)) { group in
                if let room = group.room {
                    Text(room)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(group.devices) { device in
                    QuietDeviceRow(device: device, showsRoom: group.room == nil, action: action, act: act, open: open)
                }
            }
        }
    }
}

private struct QuietDeviceRow: View {
    let device: QuietDevice
    /// Off under its room's name.
    let showsRoom: Bool
    let action: QuietDeviceRows.Action
    let act: (UUID) -> Void
    let open: (QuietDevice) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if device.opensRoom {
                Button { open(device) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the room")
            } else {
                label.accessibilityElement(children: .combine)
            }
            switch action {
            case .dismiss: button("Dismiss \(device.name)", systemImage: "xmark")
            case .putBack: button("Put Back \(device.name)", systemImage: "arrow.uturn.backward")
            }
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            QuietIcon(symbol: device.symbol, isWarning: action == .dismiss)
            // The room is beside the name where both fit on one line, else under it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { texts }
                VStack(alignment: .leading, spacing: 2) { texts }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }

    @ViewBuilder private var texts: some View {
        Text(device.name).foregroundStyle(.primary)
        if showsRoom { Text(device.roomName).font(.subheadline).foregroundStyle(.secondary) }
    }

    private func button(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Button { act(device.id) } label: {
            // The whole 44 points take the tap.
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

#if DEBUG
/// `-sampleNotResponding <few|recorder|many|dismissed>` with `-sampleHome`; `-sampleNotRespondingOpen <list|dismissed>`
/// opens its popover.
enum SampleNotResponding: String {
    case few, recorder, many, dismissed

    enum Page: String { case list, dismissed }

    static let state: SampleNotResponding? = ProcessInfo.processInfo.arguments.contains("-sampleHome")
        ? UserDefaults.standard.string(forKey: "sampleNotResponding").flatMap(SampleNotResponding.init) : nil

    static func opens(_ page: Page) -> Bool {
        guard state != nil, let chosen = UserDefaults.standard.string(forKey: "sampleNotRespondingOpen").flatMap(Page.init) else { return false }
        return chosen == page || page == .list
    }

    var recorder: RecorderStatus {
        switch self {
        case .few, .dismissed: .upToDate
        case .recorder, .many: .quiet(24, since: Calendar.current.startOfDay(for: .now))
        }
    }

    var count: Int {
        switch self {
        case .few: 4
        case .recorder: 0
        case .many: 24
        case .dismissed: 2
        }
    }

    /// The first ones start in Dismissed Alerts.
    var dismissedCount: Int {
        switch self {
        case .few: 1
        case .dismissed: 2
        case .recorder, .many: 0
        }
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: "5A3B1E00-0000-4000-8000-" + String(format: "%012d", n)) ?? UUID() }

    /// Made-up devices in the sample home's rooms.
    func devices(in rooms: [(id: String, name: String)]) -> [QuietDevice] {
        let kinds = [("Example Lamp", "lightbulb.fill"), ("Example Plug", Device.outletSymbol), ("Example Sensor", "sensor.fill")]
        guard !rooms.isEmpty else { return [] }
        return (0..<count).map { n in
            let kind = kinds[n % kinds.count], room = rooms[n / kinds.count % rooms.count]
            return QuietDevice(id: Self.id(n), name: "\(kind.0) \(n + 1)", roomID: room.id, roomName: room.name, symbol: kind.1)
        }
    }
}
#endif
