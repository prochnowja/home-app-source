import Observation
import SwiftUI

/// A slide control's writes (24). One goes out at a time; a flip meanwhile goes next, and only
/// the last one asked for.
@MainActor
@Observable
final class SlideWriter {
    /// The target asked for, until the device reports it or has had time to.
    private(set) var asked: Int?
    /// The target of the last write that failed; gone at the next one that works, or when the
    /// device's state changes.
    private(set) var failed: Int?
    @ObservationIgnored private var writing = false
    /// The last target sent; nil once the device answered it, so the same one can go out again.
    @ObservationIgnored private var sent: Int?
    /// Counts what was asked, so an old wait never ends a newer one.
    @ObservationIgnored private var asks = 0
    /// Where the device was before `asked` went out.
    private var before: Int?
    /// What it answered a write with, for `settling` after: a read that was still on its way can
    /// bring the old state once more (24c).
    private var answer: (state: Int, target: Int)?
    /// Long enough for a late read, and short enough that a hand on the lock still shows.
    static let settling: Duration = .seconds(2)

    @discardableResult
    func move(to target: Int, from state: Int? = nil, hold: Duration, write: @escaping @MainActor (Int) async -> Bool) -> Task<Void, Never>? {
        guard asked != target else { return nil }
        if asked == nil { before = state }
        answer = nil
        asked = target
        asks += 1
        guard !writing else { return nil }
        writing = true
        sent = nil
        return Task {
            while let next = asked, next != sent {
                sent = next
                if await write(next) {
                    failed = nil
                } else if asked == next, sent == next {
                    failed = next
                    asked = nil
                }
            }
            writing = false
            let waiting = asks
            try? await Task.sleep(for: hold)
            if asks == waiting { asked = nil }
        }
    }

    /// The device's state changed: what failed before is past, and what was sent is answered,
    /// unless it only got to the end it's about to leave. A target still waiting to go out stays.
    /// A lock that doesn't know yet (3, while it turns) hasn't answered.
    func reported(_ state: Int?, kind: RoomFixture.Kind, settling: Duration = SlideWriter.settling) {
        guard !isStale(state, kind) else { return }
        failed = nil
        if let answer {
            self.answer = Self.isThere(state, kind, target: answer.target) ? state.map { ($0, answer.target) } : nil
        }
        guard let asked, asked == sent, let state, state != 1 - asked, !(kind == .lock && state == 3) else { return }
        self.asked = nil
        sent = nil
        guard Self.isThere(state, kind, target: asked) else { return }
        answer = (state, asked)
        let answered = asks
        Task {
            try? await Task.sleep(for: settling)
            if asks == answered { answer = nil }
        }
    }

    /// The device as its card and popover show it: the handle, icon, color and words all read this
    /// one, so they can't disagree. Right after a write, the old state coming in late is left out;
    /// if it's still so once things settle, it shows.
    func shown(_ fixture: RoomFixture) -> RoomFixture {
        var fixture = fixture
        if let answer, isStale(fixture.state, fixture.kind) {
            fixture.state = answer.state
        } else if let asked, let before, before != asked, fixture.kind == .lock, Self.isUnknown(fixture.state) {
            // Slid back before it answered, `before` is the end asked for, and it isn't there yet.
            fixture.state = before
        }
        return fixture
    }

    private func isStale(_ state: Int?, _ kind: RoomFixture.Kind) -> Bool {
        guard let answer else { return false }
        return state == 1 - answer.target || (kind == .lock && Self.isUnknown(state))
    }

    /// At the target, or for a door on its way; not stopped or jammed.
    private static func isThere(_ state: Int?, _ kind: RoomFixture.Kind, target: Int) -> Bool {
        state == target || (kind == .garageDoor && state == (target == 0 ? 2 : 3))
    }

    private static func isUnknown(_ state: Int?) -> Bool { state == nil || state == 3 }
}

extension RoomFixture {
    /// How long a sent target shows without the device reporting it: a door or bolt takes a
    /// while to move, an outlet doesn't.
    var slideHold: Duration { kind == .outlet ? .seconds(3) : .seconds(10) }
}
