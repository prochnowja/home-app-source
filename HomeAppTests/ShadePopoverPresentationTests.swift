import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 25, A1 and A7 as far as a simulator shows them: a warning's popover presents over the shade's
/// own as a popover (on iPhone too), moves nothing, and closing it leaves the shade's open.
@MainActor
@Suite(.serialized)
struct ShadePopoverPresentationTests {
    private struct Host: View {
        let shade: RoomFixture
        let opens: AccessoryWarning.Kind?
        /// Where the shade's icon sits, down the screen.
        let anchor: CGFloat
        @State private var showing = false

        var body: some View {
            GeometryReader { screen in
                Color.gray
                    .frame(width: 58, height: 58)
                    .popover(isPresented: $showing) {
                        ShadePopover(fixture: shade, store: FakeHomeStore(automations: []), opensWarning: opens)
                    }
                    .position(x: screen.size.width / 2, y: screen.size.height * anchor)
            }
            .task { showing = true }
        }
    }

    @Test(arguments: [AccessoryWarning.Kind.lowBattery, .noResponse])
    func aWarningOpensOverTheShadesPopover(_ warning: AccessoryWarning.Kind) async throws {
        let shade = RoomFixture(id: "shade", name: "Window Shade", kind: .shade, reachable: false, state: 60, target: 60,
                                writable: true, battery: 15, lowBattery: true, canHold: true)
        try await present(Host(shade: shade, opens: warning, anchor: 0.7)) { window in
            let own = try await presented(by: window.rootViewController)
            let before = own.view.convert(own.view.bounds, to: window)
            let detail = try await presented(by: own)
            #expect(detail.presentationController is UIPopoverPresentationController)
            #expect(detail.view.bounds.width < 300)
            #expect(detail.view.bounds.height < before.height)
            #expect(same(own.view.convert(own.view.bounds, to: window), before))

            await withCheckedContinuation { done in detail.dismiss(animated: false) { done.resume() } }
            try await Task.sleep(for: .milliseconds(300))
            #expect(own.presentedViewController == nil)
            #expect(window.rootViewController?.presentedViewController === own)
            #expect(same(own.view.convert(own.view.bounds, to: window), before))
        }
    }

    @Test(arguments: [0.3, 0.7])
    func theShadesPopoverFitsWithTheIconInEitherHalf(_ anchor: Double) async throws {
        let shade = RoomFixture(id: "shade", name: "Window Shade", kind: .shade, reachable: true, state: 60, target: 60,
                                writable: true, canHold: true)
        try await present(Host(shade: shade, opens: nil, anchor: anchor)) { window in
            let own = try await presented(by: window.rootViewController)
            try await Task.sleep(for: .milliseconds(500))
            let scroll = try #require(scrollView(in: own.view))
            #expect(scroll.contentSize.height > 250)
            #expect(scroll.contentSize.height <= scroll.bounds.height + 1)
            #expect(window.bounds.contains(own.view.convert(own.view.bounds, to: window)))
        }
    }

    /// The same place, whatever a coordinate conversion rounds.
    private func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.1 && abs(a.minY - b.minY) < 0.1 && abs(a.width - b.width) < 0.1 && abs(a.height - b.height) < 0.1
    }

    private func present(_ host: Host, _ check: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: host)
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        try await check(window)
    }

    /// What it presents, once the presentation has settled.
    private func presented(by controller: UIViewController?) async throws -> UIViewController {
        for _ in 0..<60 {
            if let next = controller?.presentedViewController, !next.isBeingPresented, next.view.window != nil { return next }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(nil as UIViewController?, "nothing presented")
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
