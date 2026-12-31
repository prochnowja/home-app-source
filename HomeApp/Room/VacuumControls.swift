import Observation
import SwiftUI

/// A vacuum's popover while it's open (26): the last report, the rooms picked, and one command at
/// a time. Reports never touch a hold, and only
/// drop a pick the vacuum no longer reports.
@MainActor
@Observable
final class VacuumControls {
    typealias Vacuum = RoomFixture.Vacuum

    private(set) var status: Vacuum?
    /// It has been asked since the popover opened.
    private(set) var checked = false
    private(set) var picked: Set<UInt32> = []
    /// The command that's out, until the vacuum reports what came of it.
    private(set) var sending: Vacuum.Command?
    /// The cleaning type tapped, until the vacuum reports it or refuses.
    private(set) var askedType: Vacuum.CleaningType?
    /// The last thing that failed; gone at the next one that works, or when the state changes.
    private(set) var failed: AccessoryWarning?

    /// The state it failed in, so the icon also goes when that changed while the popover was closed.
    @ObservationIgnored private var failedIn: Vacuum.State?
    @ObservationIgnored private var hasPicks = false
    @ObservationIgnored private var typeWrite: Task<Bool, Never>?
    /// Counts what makes a report that's already on its way out of date.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private let poll: Duration

    init(settle: Duration = .seconds(5), poll: Duration = .milliseconds(500)) {
        self.settle = settle
        self.poll = poll
    }

    // MARK: What shows

    var button: VacuumButton? { status.flatMap { VacuumLogic.button($0) } }
    var holds: Bool { status.map { VacuumLogic.holds(button, $0) } ?? false }
    var warnings: [AccessoryWarning] { VacuumLogic.warnings(status, checked: checked, failed: failed) }
    var type: Vacuum.CleaningType? { status.flatMap { VacuumLogic.offersType($0) ? askedType ?? $0.cleaningType : nil } }
    /// Only between runs.
    var changesType: Bool { sending == nil && status.map { !VacuumLogic.busy($0) } ?? false }
    /// Rooms are picked only between runs; on its way back they're dimmed.
    var picksRooms: Bool { sending == nil && status.map { !VacuumLogic.busy($0) } ?? false }

    // MARK: Reports

    /// The popover opens: ask again, and pick what the vacuum has selected.
    func open() {
        epoch += 1
        status = nil
        checked = false
        hasPicks = false
        picked = []
    }

    /// Every 3 seconds while the popover is open. A command that's out asks for itself.
    func watch(_ id: String, store: any HomeStore) async {
        while !Task.isCancelled {
            if sending == nil || !checked { await refresh(id, store: store) }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func refresh(_ id: String, store: any HomeStore) async {
        let asked = epoch
        let report = await store.vacuumStatus(id)
        guard !Task.isCancelled, asked == epoch else { return }
        apply(report)
    }

    private func apply(_ report: Vacuum?) {
        if failed != nil, let report, report.state != failedIn { failed = nil }
        if status != report { status = report }
        if !checked { checked = true }
        guard let report else { return }
        if report.canSelectAreas {
            let picks = hasPicks ? VacuumLogic.picks(picked, in: report) : VacuumLogic.firstPicks(report)
            hasPicks = true
            if picked != picks { picked = picks }
        }
        if typeWrite == nil, askedType == report.cleaningType { askedType = nil }
    }

    // MARK: Taps

    func toggle(_ room: VacuumRoom.ID) {
        guard picksRooms, let status, status.canSelectAreas else { return }
        picked = VacuumLogic.toggled(room, picked, in: status)
    }

    /// Whether linking a room was saved (26b).
    func linked(_ saved: Bool) {
        if !saved {
            (failed, failedIn) = (VacuumLogic.failedLink, status?.state)
        } else if failed == VacuumLogic.failedLink {
            failed = nil
        }
    }

    /// Sends what the vacuum accepts now, or nothing. A start always names the rooms picked, for
    /// a vacuum that has any.
    @discardableResult
    func send(_ command: Vacuum.Command, to id: String, store: any HomeStore) -> Task<Void, Never>? {
        guard sending == nil, let status, status.commands.contains(command) else { return nil }
        let areas = VacuumLogic.areaIDs(picked, in: status)
        if command == .start {
            guard case .start(enabled: true) = button else { return nil }
        }
        sending = command
        let before = status.state
        return Task {
            defer { sending = nil }
            // The type tapped last goes first, and nothing starts as the wrong type.
            if command == .start, let typeWrite, !(await typeWrite.value) { return }
            epoch += 1
            let problem: AccessoryWarning?
            if command == .start, status.canSelectAreas {
                let result = await store.cleanVacuumAreas(areas, with: id)
                problem = result == .started ? nil : VacuumLogic.failed(.start, detail: result.message)
            } else {
                problem = await store.sendVacuumCommand(command, to: id) ? nil : VacuumLogic.failed(command)
            }
            epoch += 1
            (failed, failedIn) = (problem, before)
            // Until it says something new, so the old button doesn't come back for a moment.
            let deadline = ContinuousClock.now + (problem == nil ? settle : .zero)
            while true {
                await refresh(id, store: store)
                guard self.status?.state == before, ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: poll)
            }
        }
    }

    /// The next cleaning type, shown at once. One write is out at a time, and only the last type
    /// tapped goes next; a refused one goes back to what the vacuum reports.
    @discardableResult
    func nextType(_ id: String, store: any HomeStore) -> Task<Void, Never>? {
        guard changesType, let status, let type, let next = VacuumLogic.nextType(after: type, in: status.cleaningTypes) else { return nil }
        askedType = next
        guard typeWrite == nil else { return nil }
        let write = Task {
            var sent: Vacuum.CleaningType?
            var worked = true
            while let next = askedType, next != sent {
                sent = next
                worked = await store.setVacuumCleaningType(next, for: id)
                if worked {
                    failed = nil
                } else if askedType == next {
                    (failed, failedIn) = (VacuumLogic.failedType, status.state)
                    askedType = nil
                }
            }
            typeWrite = nil
            return worked
        }
        typeWrite = write
        return Task {
            _ = await write.value
            let deadline = ContinuousClock.now + settle
            // Until it reports the new type, asking at least once. A command that's out asks for
            // itself, and the new type keeps showing meanwhile.
            while askedType != nil, typeWrite == nil {
                if sending == nil {
                    await refresh(id, store: store)
                    guard askedType != nil, sending != nil || ContinuousClock.now < deadline else { break }
                }
                try? await Task.sleep(for: poll)
            }
            if typeWrite == nil { askedType = nil }
        }
    }
}

/// The right button's press (26): a quick tap, or a hold that docks. After a moment a small popover
/// shows and fills up; when it's full it docks once. Letting go sooner does nothing.
@MainActor
@Observable
final class VacuumHold {
    static let opens: Duration = .milliseconds(250)
    static let fills: Duration = .milliseconds(800)

    /// The small popover is showing.
    private(set) var showing = false
    /// How many times it has docked, for the haptic.
    private(set) var docks = 0
    @ObservationIgnored private var pressed: VacuumButton?
    /// This press was a hold, so its end isn't a tap.
    @ObservationIgnored private var held = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var forget: Task<Void, Never>?
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// The finger is down on this button.
    func press(_ button: VacuumButton, holds: Bool, dock: @escaping @MainActor () -> Void) {
        cancel()
        forget?.cancel()
        // Back on the button right after sliding off a hold: still that hold, so lifting isn't a tap.
        guard !held else { return }
        pressed = button
        guard holds else { return }
        timer = Task {
            do {
                try await sleep(Self.opens)
                try Task.checkCancellation()
                held = true
                showing = true
                try await sleep(Self.fills)
                try Task.checkCancellation()
                showing = false
                docks += 1
                dock()
            } catch {}
        }
    }

    /// The vacuum stopped accepting it, or the popover closed.
    func cancel() {
        timer?.cancel()
        timer = nil
        if showing { showing = false }
    }

    /// The finger lifted or slid off. The button's own action can come just before or after, so
    /// this press is forgotten a moment later.
    func release() {
        cancel()
        forget?.cancel()
        forget = Task {
            try? await sleep(Self.opens)
            guard !Task.isCancelled else { return }
            (pressed, held) = (nil, false)
        }
    }

    /// Whether a press that ended on the button is a tap: not after a hold, nor when the button
    /// turned into another one under the finger. The quickest taps, and a keyboard, end without
    /// their press being seen.
    func taps(_ button: VacuumButton) -> Bool {
        cancel()
        return !held && (pressed == nil || pressed == button)
    }
}
