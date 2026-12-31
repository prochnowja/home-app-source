import SwiftUI

// 35b - Lock Animation: the lock glyph opens or closes its shackle like Apple
// Home's (SF Symbols Magic Replace between lock.fill and lock.open.fill), but only when the lock
// reports a new Locked or Unlocked state. A tap, "Locking…"/"Unlocking…", Jammed, No Response,
// first appearance and unrelated redraws all draw the glyph without animating, and Reduce Motion
// makes every change a plain swap. Used by the combined door's badge and Lock tile, its Lock part
// page, and a plain lock's squircle, row and popover, so all of them move together.

/// What a lock's glyph shows, from its reported current state only (never its target, so a tap
/// and "Locking…" leave it where it is until the lock says it moved).
nonisolated enum LockGlyphState: Equatable {
    case locked, unlocked
    /// Jammed, unknown or No Response.
    case other

    init(_ lock: RoomFixture) {
        guard lock.reachable else { self = .other; return }
        switch lock.state {
        case 1: self = .locked
        case 0: self = .unlocked
        default: self = .other
        }
    }

    /// Whether the glyph's change from `old` to `new` gets the shackle animation: only a reported
    /// move between Locked and Unlocked, seen while the glyph was already on screen (`old` is nil
    /// on first appearance), and never with Reduce Motion.
    static func animates(from old: LockGlyphState?, to new: LockGlyphState, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, let old, old != .other, new != .other else { return false }
        return old != new
    }
}

extension View {
    /// Magic Replace on the lock glyph inside this view when the lock's reported state moves
    /// between Locked and Unlocked (35b); nil leaves the view as it was (not a lock).
    func lockGlyphTransition(_ lock: RoomFixture?) -> some View {
        modifier(LockGlyphTransition(state: lock.map(LockGlyphState.init)))
    }
}

private struct LockGlyphTransition: ViewModifier {
    let state: LockGlyphState?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The state last drawn; nil until the glyph appears, so its first drawing never animates.
    @State private var drawn: LockGlyphState?
    /// The last change's decision, kept until the next change so a running animation isn't cut.
    @State private var animatedLast = false

    func body(content: Content) -> some View {
        if let state {
            // Decided in the same update the glyph changes in, from the state drawn before it.
            let animate = drawn != state
                ? LockGlyphState.animates(from: drawn, to: state, reduceMotion: reduceMotion)
                : animatedLast
            content
                .contentTransition(animate ? .symbolEffect(.replace) : .identity)
                .animation(animate ? .default : nil, value: state)
                .onAppear { drawn = state }
                .onChange(of: state) { _, new in
                    animatedLast = LockGlyphState.animates(from: drawn, to: new, reduceMotion: reduceMotion)
                    drawn = new
                }
        } else {
            content
        }
    }
}
