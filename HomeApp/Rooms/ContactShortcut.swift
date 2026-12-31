import SwiftData
import SwiftUI

// 35 - Contact Sensors: Door, Freezer, Door + Lock: a contact
// sensor's squircle on the room card. It draws what it shows as (Door, Freezer, Window, Sensor),
// gray while closed (a freezer pale ice blue), amber while open and red-orange once open past its
// Alert When Open time. A door combined with its lock (option A) carries the
// lock in a small squircle badge at its corner, amber while unlocked; a tap locks or unlocks at
// once (asking first to lock an open door), and a hold opens the popover with both.

/// What the squircle and the popover's header use for a sensor's reading.
struct ContactLook {
    let glyph: Color
    let fill: Color
    /// False draws it as off (gray).
    let active: Bool

    static func make(_ reading: ContactReading, kind: ContactKind) -> ContactLook {
        switch reading.tone {
        case .unknown: ContactLook(glyph: .secondary, fill: Theme.off, active: false)
        case .closed:
            kind == .freezer ? ContactLook(glyph: Theme.iceInk, fill: Theme.ice, active: true)
                : ContactLook(glyph: .secondary, fill: Theme.off, active: false)
        case .open: ContactLook(glyph: Theme.warning, fill: Theme.warningBackground, active: true)
        case .over: ContactLook(glyph: Theme.over, fill: Theme.overBackground, active: true)
        }
    }

    /// The lock in the badge and the popover's tile: amber unless it's locked.
    static func lock(_ lock: RoomFixture) -> ContactLook {
        lock.reachable && lock.state == 1 ? ContactLook(glyph: .secondary, fill: Theme.off, active: false)
            : ContactLook(glyph: Theme.warning, fill: Theme.warningBackground, active: true)
    }

    static func lockSymbol(_ lock: RoomFixture) -> String {
        lock.reachable && lock.state == 0 ? "lock.open.fill" : "lock.fill"
    }
}

/// Everything a contact sensor's squircle and popover need from its room (35).
struct ContactContext {
    let room: RoomSnapshot
    let choices: RoomChoices
    let existing: RoomLights?
    let doorLocks: RoomDoorLocks
    /// The sensor's room's store (its Remove from Apple Home).
    let store: any HomeStore
    /// A room's store by ID, for a lock in another room (its writes and removal stay in its room).
    let storeForRoom: (String) -> (any HomeStore)?

    func lockStore(_ lock: HomeLock) -> (any HomeStore)? {
        storeForRoom(lock.roomID) ?? (lock.roomID == room.id ? store : nil)
    }
}

/// A contact sensor's squircle on the room card.
struct ContactShortcut: View {
    let sensor: RoomFixture
    let context: ContactContext

    @ScaledMetric(relativeTo: .body) private var diameter = 58.0
    @State private var showing: Bool
    @State private var lockWriter = LockWriter()

    init(sensor: RoomFixture, context: ContactContext) {
        self.sensor = sensor
        self.context = context
        _showing = State(initialValue: ContactPopover.opensFor(sensor))
    }

    private var kind: ContactKind { ContactLogic.kind(sensor.id, context.choices) }
    private var alertMinutes: Int { ContactLogic.alertMinutes(sensor.id, context.choices) }
    private var combined: CombinedLock? { context.doorLocks.combined[sensor.id] }

    var body: some View {
        // Only an open sensor with a known open time changes on its own (its minutes, then red).
        let ticks = ContactLogic.isOpen(sensor) == true && sensor.since != nil
        TimelineView(.periodic(from: .now, by: ticks ? 15 : 3600)) { timeline in
            squircle(now: ticks ? timeline.date : .now)
        }
        .popover(isPresented: $showing) {
            ContactPopover(sensor: sensor, context: context)
                .popoverContent(width: 380, padding: 24, fitsHeight: false)
        }
        .lockConfirmation(lockWriter, name: combined?.lock.fixture.name ?? "")
    }

    private func squircle(now: Date) -> some View {
        let reading = ContactLogic.reading(sensor, alertMinutes: alertMinutes, now: now)
        let look = ContactLook.make(reading, kind: kind)
        let open = reading.isOpen
        let symbol = ContactIcons.shared.symbol(for: sensor.id, kind: kind, open: open)
        let size = min(diameter, 74)
        let caption = ContactLogic.caption(sensor, reading)
        return Button(action: activate) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.39, weight: .semibold))
                .foregroundStyle(look.glyph)
                .frame(width: size, height: size)
                .background(look.fill, in: RoomShortcutShape())
                .contentShape(RoomShortcutShape())
                .overlay(alignment: .bottomTrailing) {
                    if let combined { LockBadge(lock: lockWriter.shown(combined.lock.fixture), size: size) }
                }
                .opacity(lockWriter.writing ? 0.55 : 1)
        }
        .buttonStyle(RoomShortcutStyle { showing = true })
        .accessibilityRepresentation {
            Button(action: activate) {
                Text("\(context.room.name) \(sensor.name)")
            }
            .accessibilityValue(Text(accessibilityValue(caption)))
            .accessibilityHint(combined == nil ? Text("Shows accessory details") : Text(lockHint))
            .accessibilityActions {
                Button("Show accessory details") { showing = true }
            }
        }
    }

    private func accessibilityValue(_ caption: String) -> String {
        guard let combined else { return caption }
        return "\(caption), \(lockWriter.shown(combined.lock.fixture).lockWord)"
    }

    private var lockHint: String {
        guard let combined else { return "" }
        switch LockTap.decide(doorOpen: ContactLogic.isOpen(sensor), lock: combined.lock.fixture) {
        case .unlock: return String(localized: "Unlocks the door")
        case .lock, .confirmLock: return String(localized: "Locks the door")
        case .unavailable: return String(localized: "Shows accessory details")
        }
    }

    /// A tap: a combined door locks or unlocks (A6); a plain sensor, which has nothing to switch,
    /// opens its popover.
    private func activate() {
        guard let combined else {
            showing = true
            return
        }
        let tap = LockTap.decide(doorOpen: ContactLogic.isOpen(sensor), lock: combined.lock.fixture)
        if tap == .unavailable {
            showing = true
        } else {
            lockWriter.tap(tap, lock: combined.lock, store: context.lockStore(combined.lock))
        }
    }
}

/// The lock's small squircle at the door's corner (option A, a squircle not a circle): gray while locked, amber while unlocked.
struct LockBadge: View {
    let lock: RoomFixture
    let size: CGFloat

    var body: some View {
        let look = ContactLook.lock(lock)
        let side = size * 0.38
        Image(systemName: ContactLook.lockSymbol(lock))
            .font(.system(size: side * 0.52, weight: .bold))
            .foregroundStyle(look.active ? look.glyph : Color.secondary)
            .frame(width: side, height: side)
            .background(look.active ? look.fill : Theme.surface, in: RoomShortcutShape())
            // The card's white between the badge and the door's squircle.
            .padding(2)
            .background(Theme.surface, in: RoomShortcutShape())
            .offset(x: 5, y: 5)
            .lockGlyphTransition(lock)
            .accessibilityHidden(true)
    }
}

/// A combined door's lock writes (A6): the tap's decision, "Lock anyway?" for an open door, the
/// target sent to the lock's own room, and a failure said plainly. While a write is out the lock
/// shows its target as moving; after it, the lock's own reported state, never a guess.
@MainActor
@Observable
final class LockWriter {
    private(set) var writing = false
    /// The lock waiting on "Lock anyway?", with its store.
    var confirming: HomeLock?
    /// "Couldn't Lock" or "Couldn't Unlock" after a write HomeKit refused or the lock didn't answer.
    var failure: String?
    @ObservationIgnored private var pendingStore: (any HomeStore)?
    /// The target being written, shown as "Locking…" until the write returns.
    private var target: Int?

    /// The lock as shown: its reported state, with the target being written while one is out.
    func shown(_ lock: RoomFixture) -> RoomFixture {
        guard writing, let target else { return lock }
        var shown = lock
        shown.target = target
        return shown
    }

    func tap(_ decision: LockTap, lock: HomeLock, store: (any HomeStore)?) {
        guard !writing else { return }
        failure = nil
        switch decision {
        case .confirmLock:
            confirming = lock
            pendingStore = store
        case .lock, .unlock:
            write(decision.target ?? 1, lock: lock, store: store)
        case .unavailable:
            break
        }
    }

    /// "Lock" in "The door is open. Lock anyway?".
    func confirm() {
        guard let lock = confirming else { return }
        let store = pendingStore
        confirming = nil
        pendingStore = nil
        write(1, lock: lock, store: store)
    }

    func cancel() {
        confirming = nil
        pendingStore = nil
    }

    private func write(_ target: Int, lock: HomeLock, store: (any HomeStore)?) {
        guard let store else {
            failure = Self.failureText(target)
            return
        }
        writing = true
        self.target = target
        Task {
            let succeeded = await store.updateFixture(lock.id, target: target)
            writing = false
            self.target = nil
            if !succeeded { failure = Self.failureText(target) }
        }
    }

    static func failureText(_ target: Int) -> String {
        target == 1 ? String(localized: "Couldn’t Lock") : String(localized: "Couldn’t Unlock")
    }
}

private extension View {
    /// "The door is open. Lock anyway?" from the card's squircle (A6), and a failed write said in
    /// an alert, since the squircle has no room for text.
    func lockConfirmation(_ writer: LockWriter, name: String) -> some View {
        modifier(LockConfirmation(writer: writer, name: name))
    }
}

private struct LockConfirmation: ViewModifier {
    @Bindable var writer: LockWriter
    let name: String

    func body(content: Content) -> some View {
        content
            .confirmationDialog(Text("The door is open. Lock anyway?"), isPresented: Binding(
                get: { writer.confirming != nil }, set: { if !$0 { writer.cancel() } }
            ), titleVisibility: .visible) {
                Button("Lock") { writer.confirm() }
                Button("Cancel", role: .cancel) { writer.cancel() }
            }
            .alert(Text(writer.failure ?? ""), isPresented: Binding(
                get: { writer.failure != nil }, set: { if !$0 { writer.failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("\(name) didn’t respond. Check that it has power and is in range, then try again.")
            }
    }
}
