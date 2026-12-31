import CoreGraphics
import Testing
@testable import HomeApp

/// A room's lists stay clear of the height that can freeze the app as the room opens. The freeze
/// itself isn't tested here: it never returns, so it would stop the whole run.
struct TitledScrollViewTests {
    private let wide = TitleSpace(size: CGSize(width: 605, height: 834), top: 138, bottom: 100)

    @Test func aboutTheVisibleHeightGetsSpaceAtItsEnd() {
        #expect(wide.visible == 596)
        // What froze on an 11-inch iPad on its side, with and without the full title.
        for height in stride(from: 552.0, through: 642, by: 1) {
            #expect(TitleSpace.height(height, visible: wide.visible, margin: 60) == 656)
        }
    }

    @Test func otherHeightsStayAsTheyAre() {
        for height: CGFloat in [0, 200, 536, 656, 657, 2000] {
            #expect(TitleSpace.height(height, visible: wide.visible, margin: 60) == height)
        }
        #expect(TitleSpace.height(580, visible: nil, margin: 60) == 580)
        // A keyboard or a very small window leaves no space to speak of.
        #expect(TitleSpace.height(40, visible: 30, margin: 60) == 40)
    }

    @Test func aCollapsedTitleDoesNotChangeTheSpace() {
        let collapsed = TitleSpace(size: wide.size, top: 86, bottom: 100)
        #expect(collapsed.keepingTitle(of: wide) == wide)
        #expect(wide.keepingTitle(of: collapsed) == wide)
    }

    @Test func turningTheScreenStartsAgain() {
        let turned = TitleSpace(size: CGSize(width: 834, height: 1210), top: 86, bottom: 100)
        #expect(turned.keepingTitle(of: wide) == turned)
        // A taller prompt bar counts right away.
        let taller = TitleSpace(size: wide.size, top: 86, bottom: 160)
        #expect(taller.keepingTitle(of: wide) == TitleSpace(size: wide.size, top: 138, bottom: 160))
    }
}
