import CoreFoundation
import Testing
@testable import HomeApp

struct RoomShortcutLayoutTests {
    private let regular = RoomShortcutSizing(diameter: 58)

    @Test func gridWidensForSixTargetsAndKeepsTwoColumnsWhenTheyMustWrap() {
        #expect(regular.roomColumns(in: 591, accessibilitySize: false) == 1)
        #expect(regular.roomColumns(in: 592, accessibilitySize: false) == 2)
        #expect(regular.roomColumns(in: 798, accessibilitySize: false) == 2)
        #expect(regular.roomColumns(in: 1199, accessibilitySize: false) == 2)
        #expect(regular.roomColumns(in: 1200, accessibilitySize: false) == 3)
        #expect(regular.roomColumns(in: 1484, accessibilitySize: false) == 3)
        #expect(regular.roomColumns(in: 1484, accessibilitySize: true) == 1)
    }

    @Test func sixFitsWithFourPointGapsAndAdjacentRoomsUseTheSameSpacing() {
        let full = regular.rows(for: 6, in: 388)
        #expect(full.counts == [6])
        #expect(full.gap == 8)

        let tight = regular.rows(for: 6, in: 368)
        let sparse = regular.rows(for: 5, in: 368)
        #expect(tight.counts == [6])
        #expect(tight.gap == 4)
        #expect(sparse.counts == [5])
        #expect(sparse.gap == tight.gap)
    }

    @Test func wrappedRowsStayBalancedAndNeverExceedSixTargets() {
        #expect(regular.rows(for: 1, in: 368).counts == [1])
        #expect(regular.rows(for: 6, in: 367).counts == [3, 3])
        #expect(regular.rows(for: 7, in: 492).counts == [4, 3])
        #expect(regular.rows(for: 12, in: 700).counts == [6, 6])
        #expect(regular.rows(for: 13, in: 700).counts == [5, 4, 4])
        #expect(RoomShortcutSizing(diameter: 74).rows(for: 7, in: 369).counts == [4, 3])
    }
}
