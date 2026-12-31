import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 24, A1 as far as a simulator shows it: the narrow popover opens whole wherever its icon is, on
/// iPhone too.
@MainActor
@Suite(.serialized)
struct SlidePopoverPresentationTests {
    private struct Host: View {
        let anchor: CGFloat
        /// A plug with every row (37), else a garage door.
        var plug = false
        @State private var showing = false

        var body: some View {
            let door = RoomFixture(id: "door", name: "Garage Door", kind: .garageDoor, reachable: true, state: 1, target: 1, writable: true)
            let outlet = RoomFixture(id: "plug.c", name: "Plug", kind: .outlet, reachable: true, state: 1, target: 1, writable: true)
            let removal = AccessoryRemoval(id: UUID(), name: "Plug", model: nil, reachable: true, option: .remove {})
            GeometryReader { screen in
                Color.gray
                    .frame(width: 58, height: 58)
                    .fittedPopover(isPresented: $showing, height: plug ? 664 : 620) {
                        SlidePopover(fixture: plug ? outlet : door, writer: SlideWriter(), removal: plug ? removal : nil) { _ in true }
                            .environment(\.deviceRoom, plug ? Self.room(outlet) : nil)
                    }
                    .position(x: screen.size.width / 2, y: screen.size.height * anchor)
            }
            .task { showing = true }
        }

        private static func room(_ outlet: RoomFixture) -> DeviceRoomContext {
            let device = Device(id: "plug", name: "Plug", kind: .outlet, reachable: true, unreachableSince: nil,
                                channels: [Channel(id: outlet.id, name: "Plug", isOn: true, level: nil, canBeFan: true, lightByDefault: false)],
                                roomLightByDefault: false)
            let room = RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [device], air: [], media: [], fixtures: [outlet])
            return DeviceRoomContext(room: room, choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in },
                                     setShownAs: { _, _ in }, setRelay: { _, _ in })
        }
    }

    @Test(arguments: [0.2, 0.5, 0.65, 0.9])
    func itFitsWhereverTheIconIs(_ anchor: Double) async throws {
        try await fits(Host(anchor: anchor))
    }

    @Test(arguments: [0.2, 0.5, 0.65, 0.9])
    func aPlugWithEveryRowFitsToo(_ anchor: Double) async throws {
        try await fits(Host(anchor: anchor, plug: true), taller: 560)
    }

    private func fits(_ host: Host, taller least: CGFloat = 280) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: host)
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
        #expect(abs(popover.view.bounds.width - SlidePopover.width) < 1)
        let scroll = try #require(scrollView(in: popover.view))
        #expect(scroll.contentSize.height > least)
        #expect(scroll.contentSize.height <= scroll.bounds.height + 1, "\(scroll.contentSize.height) in \(scroll.bounds.height)")
        #expect(window.bounds.contains(popover.view.convert(popover.view.bounds, to: window)))
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
