import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 26, V1 as far as a simulator shows it: the popover opens whole wherever its icon is, on iPhone
/// too, and its line of rooms doesn't widen it.
@MainActor
@Suite(.serialized)
struct VacuumPopoverPresentationTests {
    private struct Host: View {
        let anchor: CGFloat
        let store: SampleHomeStore
        let vacuum: RoomFixture
        let container: ModelContainer
        @State private var showing = false
        @State private var controls = VacuumControls()

        var body: some View {
            GeometryReader { screen in
                Color.gray
                    .frame(width: 58, height: 58)
                    .fittedPopover(isPresented: $showing, height: 470) {
                        VacuumPopover(fixture: vacuum, controls: controls, store: store)
                    }
                    .position(x: screen.size.width / 2, y: screen.size.height * anchor)
            }
            // With rooms to link to, so each area's button has its menu (26b).
            .environment(\.vacuumHome, VacuumHome(rooms: SampleHomeStore.otherRooms()))
            .modelContainer(container)
            .task { showing = true }
        }
    }

    @Test(arguments: [0.2, 0.5, 0.65, 0.9])
    func itFitsWhereverTheIconIs(_ anchor: Double) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let room = try #require(SampleHomeStore.otherRooms().first { room in
            room.fixtures.contains { $0.id == SampleHomeStore.sampleMappedVacuumID }
        })
        let vacuum = try #require(room.fixtures.first { $0.kind == .vacuum })
        let container = try ModelContainer(for: RoomCleaningMapping.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.insert(RoomCleaningMapping(roomID: room.id, vacuumID: vacuum.id, areaIDs: [2]))
        let store = SampleHomeStore(room: room)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(anchor: anchor, store: store, vacuum: vacuum,
                                                                          container: container))
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        var shown: UIViewController?
        for _ in 0..<60 where shown == nil {
            try await Task.sleep(for: .milliseconds(50))
            if let next = window.rootViewController?.presentedViewController, !next.isBeingPresented { shown = next }
        }
        let popover = try #require(shown)
        try await Task.sleep(for: .milliseconds(500))
        #expect(popover.view.bounds.width <= VacuumPopover.width + 1)
        let scroll = try #require(scrollView(in: popover.view))
        #expect(scroll.contentSize.height > 250)
        #expect(scroll.contentSize.height <= scroll.bounds.height + 1)
        #expect(window.bounds.contains(popover.view.convert(popover.view.bounds, to: window)))
        // Each area's button has the menu on a hold, and a tap still picks it; Whole Home has none (26b).
        let menus = buttons(in: popover.view).filter(\.isContextMenuInteractionEnabled)
        #expect(menus.count == 5)
        #expect(menus.allSatisfy { !$0.showsMenuAsPrimaryAction })
        // A refresh that changes something else keeps the same buttons. (That an open
        // menu stays open is a device check.)
        _ = await store.setVacuumCleaningType(.mop, for: vacuum.id)
        try await Task.sleep(for: .seconds(3.5))
        let later = buttons(in: popover.view).filter(\.isContextMenuInteractionEnabled)
        #expect(later.map(ObjectIdentifier.init) == menus.map(ObjectIdentifier.init))
    }

    private func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { subview in ((subview as? UIButton).map { [$0] } ?? []) + buttons(in: subview) }
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
