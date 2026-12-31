import SwiftData
import SwiftUI

// 35 - Contact Sensors: Door, Freezer, Door + Lock: a contact
// sensor's popover, from holding its squircle (or a tap, for a sensor with nothing to switch).
// A plain sensor: its header ("Open 6 min · since 2:14 PM"), the bar to its alert while open, then
// Alert When Open ›, Combine With Lock… (a Door), Automations ›, Show As ›, Change Icon › and
// Remove from Apple Home. A door combined with its lock: "Closed · Locked", a Door tile and a Lock
// tile (tap to lock or unlock), the lock's last action and battery, Alert When Open, Automations
// (both parts'), Change Icon, the Parts (each with its own Remove from Apple Home) and Separate
// Door and Lock. Each row's page opens inside the same popover.

/// A page the contact sensor's popover pushes (35).
enum ContactPage: String, Hashable, CaseIterable {
    case alert, combine, showAs, icon, automations, usage, showIn, doorSensor, lock

    /// `-sampleContactPage <page>` with `-sampleHome` (debug): the first contact popover that
    /// opens starts on that page, for screenshots.
    static var opensPage: ContactPage? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleContactPage").flatMap(ContactPage.init(rawValue:))
        #else
        return nil
        #endif
    }
}

extension ContactKind {
    var title: LocalizedStringKey {
        switch self {
        case .door: "Door"
        case .freezer: "Freezer"
        case .window: "Window"
        case .sensor: "Sensor"
        }
    }

    var text: String {
        switch self {
        case .door: String(localized: "Door")
        case .freezer: String(localized: "Freezer")
        case .window: String(localized: "Window")
        case .sensor: String(localized: "Sensor")
        }
    }
}

struct ContactPopover: View {
    let sensor: RoomFixture
    let context: ContactContext

    @Environment(\.modelContext) private var modelContext
    @State private var page = ContactPage.opensPage
    @State private var lockWriter = LockWriter()

    /// `-sampleContact "<name>"` with `-sampleHome` (debug): that sensor's popover opens.
    static func opensFor(_ sensor: RoomFixture) -> Bool {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return false }
        return UserDefaults.standard.string(forKey: "sampleContact") == sensor.name
        #else
        return false
        #endif
    }

    private var kind: ContactKind { ContactLogic.kind(sensor.id, context.choices) }
    private var alertMinutes: Int { ContactLogic.alertMinutes(sensor.id, context.choices) }
    private var combined: CombinedLock? { context.doorLocks.combined[sensor.id] }
    /// The lock's rooms, where the door shows with it (F53, S4).
    private var alsoShowIn: AlsoShowIn? {
        combined.flatMap { AlsoShowIn.make($0.lock.id, kind: .lock, room: context.room, store: context.store, context: modelContext) }
    }
    private var automations: [RoomAutomation] {
        combined?.automations ?? DeviceAutomations.using([sensor.id], in: context.room)
    }

    var body: some View {
        let ticks = ContactLogic.isOpen(sensor) == true && sensor.since != nil
        TimelineView(.periodic(from: .now, by: ticks ? 15 : 3600)) { timeline in
            content(now: ticks ? timeline.date : .now)
        }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        if let page {
            pageView(page)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ViewThatFits(in: .vertical) {
                main(now: now).fixedSize(horizontal: false, vertical: true)
                ScrollView { main(now: now) }
            }
        }
    }

    // MARK: Main

    private func main(now: Date) -> some View {
        let reading = ContactLogic.reading(sensor, alertMinutes: alertMinutes, now: now)
        let symbol = ContactIcons.shared.symbol(for: sensor.id, kind: kind, open: reading.isOpen)
        return VStack(alignment: .leading, spacing: 14) {
            if let combined {
                let lock = lockWriter.shown(combined.lock.fixture)
                let look = combinedLook(reading, lock: lock)
                AccessoryPopoverHeader(name: sensor.name, systemImage: symbol, color: look.glyph, tint: look.fill,
                                       active: look.active,
                                       status: "\(ContactLogic.caption(sensor, reading)) · \(lock.lockWord)", large: true)
                tiles(reading: reading, symbol: symbol, combined: combined, lock: lock)
            } else {
                let look = ContactLook.make(reading, kind: kind)
                AccessoryPopoverHeader(name: sensor.name, systemImage: symbol, color: look.glyph, tint: look.fill,
                                       active: look.active, status: ContactLogic.status(sensor, reading), large: true)
            }
            countdown(reading)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                PopoverSettingRow(title: "Alert When Open", systemImage: "bell",
                                  value: ContactLogic.alertText(alertMinutes)) { page = .alert }
                if combined == nil, kind == .door {
                    PopoverSettingRow(title: "Combine With Lock…", systemImage: "link") { page = .combine }
                }
                PopoverSettingRow(title: "Automations", systemImage: "clock",
                                  value: automations.isEmpty ? String(localized: "None") : automations.count.formatted()) {
                    page = .automations
                }
                if AppRole.current == .setup {
                    PopoverSettingRow(title: "Usage", systemImage: "chart.bar") { page = .usage }
                }
                if let places = alsoShowIn {
                    PopoverSettingRow(title: "Also Show In", systemImage: "square.on.square", value: places.value) { page = .showIn }
                }
                if combined == nil {
                    PopoverSettingRow(title: "Show As", systemImage: "square.on.circle", value: kind.text) { page = .showAs }
                }
                PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { page = .icon }
                if combined == nil, let removal = context.store.accessoryRemoval(for: .service(sensor.id)) {
                    AccessoryRemovalRow(accessory: removal)
                }
            }
            if let combined { parts(combined) }
        }
    }

    /// The combined header: red-orange past the alert, amber while the door's open or the lock's
    /// unlocked, else gray.
    private func combinedLook(_ reading: ContactReading, lock: RoomFixture) -> ContactLook {
        if reading.tone == .over || reading.isOpen { return ContactLook.make(reading, kind: .door) }
        return ContactLook.lock(lock)
    }

    /// While open with an alert (A4): the bar to its time, and "Alert in 4 min" or "Open past
    /// 5 min". Open with no known open time says why there's no count.
    @ViewBuilder private func countdown(_ reading: ContactReading) -> some View {
        if reading.isOpen, alertMinutes > 0 {
            if let progress = reading.progress, let line = ContactLogic.alertLine(reading, alertMinutes: alertMinutes) {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress)
                        .tint(reading.tone == .over ? Theme.overBar : Theme.warningBar)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(.subheadline.weight(reading.tone == .over ? .semibold : .regular))
                        .foregroundStyle(reading.tone == .over ? Theme.over : Color.secondary)
                }
            } else {
                Text("No countdown: it opened while the app wasn’t watching.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Combined door (A6, A7)

    private func tiles(reading: ContactReading, symbol: String, combined: CombinedLock, lock: RoomFixture) -> some View {
        let doorLook = ContactLook.make(reading, kind: .door)
        let lockLook = ContactLook.lock(lock)
        let decision = LockTap.decide(doorOpen: ContactLogic.isOpen(sensor), lock: combined.lock.fixture)
        let since = reading.tone != .unknown ? sensor.since : nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ContactTile(symbol: symbol, title: ContactLogic.caption(sensor, reading),
                            detail: since.map { String(localized: "since \($0.formatted(date: .omitted, time: .shortened))") },
                            look: doorLook)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Door"))
                    .accessibilityValue(Text(ContactLogic.status(sensor, reading)))
                Button {
                    lockWriter.tap(decision, lock: combined.lock, store: context.lockStore(combined.lock))
                } label: {
                    ContactTile(symbol: ContactLook.lockSymbol(lock), title: lock.lockWord,
                                detail: lock.lockMoving ?? tapText(decision), look: lockLook)
                        .lockGlyphTransition(lock)
                }
                .buttonStyle(.plain)
                .disabled(decision == .unavailable || lockWriter.writing)
                .accessibilityLabel(Text("Lock"))
                .accessibilityValue(Text(lock.lockMoving ?? lock.lockWord))
                .accessibilityHint(Text(tapText(decision) ?? ""))
            }
            if lockWriter.confirming != nil {
                HStack(spacing: 12) {
                    Text("The door is open. Lock anyway?")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") { lockWriter.cancel() }
                    Button("Lock") { lockWriter.confirm() }
                        .fontWeight(.semibold)
                }
                .foregroundStyle(Theme.warning)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if let failure = lockWriter.failure {
                Text("\(failure). \(combined.lock.fixture.name) didn’t respond.")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }
            let facts = [lock.lockActionText,
                         lock.battery.map { String(localized: "Lock battery \($0)%") }].compactMap { $0 }
            if !facts.isEmpty {
                Text(facts.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tapText(_ decision: LockTap) -> String? {
        switch decision {
        case .unlock: String(localized: "Tap to Unlock")
        case .lock, .confirmLock: String(localized: "Tap to Lock")
        case .unavailable: nil
        }
    }

    /// Parts: Door Sensor › and Lock ›, each with its own Remove from Apple Home, then Separate
    /// Door and Lock, which brings back both squircles (A7).
    private func parts(_ combined: CombinedLock) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Parts")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 2)
            ContactPartRow(title: "Door Sensor", subtitle: partSubtitle(sensor.name, battery: sensor.battery),
                           systemImage: "sensor.fill") { page = .doorSensor }
            ContactPartRow(title: "Lock", subtitle: lockSubtitle(combined.lock), systemImage: "lock.fill") { page = .lock }
            Divider().padding(.vertical, 6)
            Button(role: .destructive) {
                setDoorLock(nil)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "personalhotspot.slash")
                        .font(.body.weight(.medium))
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text("Separate Door and Lock")
                    Spacer(minLength: 8)
                }
                .foregroundStyle(Theme.over)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Text("Each part’s page keeps its own Remove from Apple Home.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func partSubtitle(_ name: String, battery: Int?) -> String {
        guard let battery else { return name }
        return String(localized: "\(name) · battery \(battery)%")
    }

    /// The lock's name, and its room's where it's in another room.
    private func lockSubtitle(_ lock: HomeLock) -> String {
        let name = lock.roomID == context.room.id ? lock.fixture.name : "\(lock.fixture.name) · \(lock.roomName)"
        return partSubtitle(name, battery: lock.fixture.battery)
    }

    // MARK: Pages

    @ViewBuilder private func pageView(_ page: ContactPage) -> some View {
        let back = { self.page = nil }
        switch page {
        case .alert:
            AlertWhenOpenPage(minutes: alertMinutes, back: back) { setOpenAlert($0) }
        case .combine:
            CombineWithLockPage(candidates: context.doorLocks.candidates, roomID: context.room.id, back: back) { lock in
                setDoorLock(lock.id)
                self.page = nil
            }
        case .showAs:
            ContactShowAsPage(current: kind, back: back) { choice in
                setKind(choice)
                self.page = nil
            }
        case .icon:
            ContactIconPicker(sensorID: sensor.id, kind: kind, back: back)
        case .automations:
            DeviceAutomationsPage(automations: automations, back: back)
        case .usage:
            DeviceUsagePage(subject: .contact(sensor.id, lock: combined?.lock.id), back: back)
        case .showIn:
            if let places = alsoShowIn {
                AlsoShowInPage(places: places, back: back)
            } else {
                Color.clear.frame(height: 0).onAppear(perform: back)
            }
        case .doorSensor:
            ContactPartPage(title: "Door Sensor", name: sensor.name, symbol: "sensor.fill",
                            status: partSubtitle(ContactLogic.caption(sensor, ContactLogic.reading(sensor, alertMinutes: 0, now: .now)),
                                                 battery: sensor.battery),
                            removal: context.store.accessoryRemoval(for: .service(sensor.id)), back: back)
        case .lock:
            if let combined {
                ContactPartPage(title: "Lock", name: combined.lock.fixture.name, symbol: ContactLook.lockSymbol(combined.lock.fixture),
                                status: combined.lock.roomID == context.room.id ? combined.lock.fixture.lockWord
                                    : "\(combined.lock.fixture.lockWord) · \(combined.lock.roomName)",
                                removal: context.lockStore(combined.lock)?.accessoryRemoval(for: .service(combined.lock.id)),
                                back: back)
                    .lockGlyphTransition(combined.lock.fixture)
            } else {
                Color.clear.frame(height: 0).onAppear(perform: back)
            }
        }
    }

    // MARK: Saving (stored in the room's choices; nothing in HomeKit changes)

    private var record: RoomLights? {
        context.existing ?? RoomLightsEditing.find(context.room.id, in: RoomLightsEditing.all(in: modelContext))
    }

    private func setKind(_ choice: ContactKind) {
        guard choice != kind else { return }
        RoomLightsEditing.setContactKind(sensor.id, choice, roomID: context.room.id, existing: record, in: modelContext)
        // Show As puts the icon back to the kind's own.
        ContactIcons.shared.set(nil, for: sensor.id)
        RoomLightsEditing.save(modelContext)
    }

    private func setOpenAlert(_ minutes: Int) {
        RoomLightsEditing.setOpenAlert(sensor.id, minutes: minutes, roomID: context.room.id, existing: record, in: modelContext)
        RoomLightsEditing.save(modelContext)
    }

    private func setDoorLock(_ lockID: String?) {
        RoomLightsEditing.setDoorLock(lockID, for: sensor.id, roomID: context.room.id, existing: record, in: modelContext)
        RoomLightsEditing.save(modelContext)
    }
}

/// A tile in the combined popover (the mockup's two tiles): the part's symbol, its state, and a
/// short line under it.
private struct ContactTile: View {
    let symbol: String
    let title: String
    let detail: String?
    let look: ContactLook

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.caption)
                    .opacity(0.85)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(look.active ? look.glyph : Color.secondary)
        .frame(maxWidth: .infinity, minHeight: 84)
        .padding(8)
        .background(look.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A part's row: its icon in the accent, "Door Sensor" or "Lock" with its name under it, a chevron.
private struct ContactPartRow: View {
    let title: LocalizedStringKey
    let subtitle: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Alert When Open (A3): Off, 1, 2, 5, 10, 15 or 30 minutes, the current one filled.
private struct AlertWhenOpenPage: View {
    let minutes: Int
    let back: () -> Void
    let pick: (Int) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var cell = 44.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Alert When Open", back: back)
            Text("Minutes")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 6)], spacing: 6) {
                ForEach(ContactLogic.alertStops, id: \.self) { stop in
                    let selected = stop == minutes
                    Button { pick(stop) } label: {
                        Text(stop == 0 ? String(localized: "Off") : stop.formatted())
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(selected ? Theme.accent : Theme.field,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(ContactLogic.alertText(stop)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text("The app keeps the time, since Apple Home can’t wait before it alerts.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Combine With Lock… (A5, 31's Add Relay): every lock in the home not yet with a door, this
/// room's first, each with its room and state. Picking one combines it with this door.
private struct CombineWithLockPage: View {
    let candidates: [HomeLock]
    let roomID: String
    let back: () -> Void
    let pick: (HomeLock) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Combine With Lock", back: back)
            Text("Pick the lock on this same door. The door then shows as one squircle with both.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if candidates.isEmpty {
                Text("No other lock in this home.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(candidates) { lock in
                            row(lock)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 420)
            }
        }
    }

    private func row(_ lock: HomeLock) -> some View {
        Button { pick(lock) } label: {
            HStack(spacing: 12) {
                Image(systemName: ContactLook.lockSymbol(lock.fixture))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(lock.fixture.name).foregroundStyle(.primary)
                    Text("\(lock.roomName) · \(lock.fixture.lockWord)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Show As (A1): Door, Freezer, Window or Sensor, the current one checked.
private struct ContactShowAsPage: View {
    let current: ContactKind
    let back: () -> Void
    let pick: (ContactKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Show As", back: back)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ContactKind.allCases, id: \.self) { choice in
                    Button { pick(choice) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: ContactIcons.defaultSymbol(for: choice))
                                .font(.body.weight(.medium))
                                .foregroundStyle(choice == .freezer ? Theme.iceInk : Theme.accent)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            Text(choice.title).foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if choice == current {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Theme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(choice == current ? .isSelected : [])
                }
            }
        }
    }
}

/// Change Icon (A9): Default (the kind's own), then the symbols in their groups, larger than the
/// lights' grid (more options to choose from), the chosen one ringed in the accent.
private struct ContactIconPicker: View {
    let sensorID: String
    let kind: ContactKind
    let back: () -> Void

    private let icons = ContactIcons.shared
    @ScaledMetric(relativeTo: .title3) private var cell = 52.0
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    var body: some View {
        let chosen = icons.chosen(for: sensorID)
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Change Icon", back: back)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Button { pick(nil) } label: {
                            HStack(spacing: 10) {
                                IconSquare(systemImage: ContactIcons.defaultSymbol(for: kind), color: Theme.accent,
                                           tint: Theme.selection, active: true, size: 32)
                                Text("Default").foregroundStyle(.primary)
                                Spacer()
                                if chosen == nil {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent).fontWeight(.semibold)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen == nil ? .isSelected : [])
                        ForEach(ContactIcons.groups, id: \.title) { group in
                            Text(group.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: columns, spacing: 8) {
                                ForEach(group.symbols, id: \.self) { symbol in
                                    symbolButton(symbol, selected: symbol == chosen)
                                }
                            }
                        }
                    }
                    // Room for the chosen icon's 2pt ring at the edges.
                    .padding(2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    if let chosen { proxy.scrollTo(chosen, anchor: .center) }
                }
            }
            .frame(maxHeight: 460)
        }
    }

    private func symbolButton(_ symbol: String, selected: Bool) -> some View {
        Button { pick(symbol) } label: {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(selected ? Theme.accent : Color.primary)
                .frame(maxWidth: .infinity, minHeight: cell)
                .background(selected ? Theme.selection : Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(symbol)
        .accessibilityLabel(Text(ContactIcons.label(symbol)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ symbol: String?) {
        icons.set(symbol, for: sensorID)
        back()
    }
}

/// A part's own page (A7): its name and state, then its own Remove from Apple Home.
private struct ContactPartPage: View {
    let title: LocalizedStringKey
    let name: String
    let symbol: String
    let status: String
    let removal: AccessoryRemoval?
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: title, back: back)
            HStack(spacing: 10) {
                IconSquare(systemImage: symbol, color: .secondary, tint: Theme.off, active: false, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.headline)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if let removal {
                Divider()
                AccessoryRemovalRow(accessory: removal)
            }
        }
    }
}
