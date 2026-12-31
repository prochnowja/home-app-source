import Testing
@testable import HomeApp

/// 35b - Lock Animation: the shackle animates only when the lock reports a new Locked or Unlocked
/// state, never on a tap ("Locking…"), Jammed, No Response, first appearance, an unrelated redraw
/// or with Reduce Motion.
@MainActor
struct LockGlyphTests {
    private func lock(state: Int?, target: Int? = nil, reachable: Bool = true) -> RoomFixture {
        RoomFixture(id: "lock", name: "Lock", kind: .lock, reachable: reachable, state: state,
                    target: target ?? state, writable: true)
    }

    @Test func theGlyphFollowsTheReportedStateOnly() {
        #expect(LockGlyphState(lock(state: 1)) == .locked)
        #expect(LockGlyphState(lock(state: 0)) == .unlocked)
        #expect(LockGlyphState(lock(state: 2)) == .other)
        #expect(LockGlyphState(lock(state: 3)) == .other)
        #expect(LockGlyphState(lock(state: nil)) == .other)
        #expect(LockGlyphState(lock(state: 0, reachable: false)) == .other)
        // A tap's "Locking…" or "Unlocking…" moves only the target, so the glyph stays put.
        #expect(LockGlyphState(lock(state: 0, target: 1)) == .unlocked)
        #expect(LockGlyphState(lock(state: 1, target: 0)) == .locked)
    }

    @Test func aReportedLockOrUnlockAnimates() {
        #expect(LockGlyphState.animates(from: .unlocked, to: .locked, reduceMotion: false))
        #expect(LockGlyphState.animates(from: .locked, to: .unlocked, reduceMotion: false))
    }

    @Test func nothingElseAnimates() {
        // First appearance.
        #expect(!LockGlyphState.animates(from: nil, to: .locked, reduceMotion: false))
        #expect(!LockGlyphState.animates(from: nil, to: .unlocked, reduceMotion: false))
        // An unrelated redraw.
        #expect(!LockGlyphState.animates(from: .locked, to: .locked, reduceMotion: false))
        #expect(!LockGlyphState.animates(from: .unlocked, to: .unlocked, reduceMotion: false))
        // Jammed or No Response, either way.
        #expect(!LockGlyphState.animates(from: .unlocked, to: .other, reduceMotion: false))
        #expect(!LockGlyphState.animates(from: .locked, to: .other, reduceMotion: false))
        #expect(!LockGlyphState.animates(from: .other, to: .locked, reduceMotion: false))
        #expect(!LockGlyphState.animates(from: .other, to: .unlocked, reduceMotion: false))
    }

    @Test func reduceMotionNeverAnimates() {
        #expect(!LockGlyphState.animates(from: .unlocked, to: .locked, reduceMotion: true))
        #expect(!LockGlyphState.animates(from: .locked, to: .unlocked, reduceMotion: true))
    }
}
