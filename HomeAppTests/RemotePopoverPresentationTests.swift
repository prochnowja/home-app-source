import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 27, A1 as far as a simulator shows it: a four-button remote opens whole wherever its icon is, on
/// iPhone too.
@MainActor
@Suite(.serialized)
struct RemotePopoverPresentationTests {
    private struct Host: View {
        let anchor: CGFloat
        @State private var showing = false
        @State private var store = SampleHomeStore()
        @State private var runner = RemoteRunner()

        var body: some View {
            GeometryReader { screen in
                Color.gray
                    .frame(width: 58, height: 58)
                    .fittedPopover(isPresented: $showing, height: 438) {
                        if let remote = store.room?.fixtures.first(where: { $0.id == SampleHomeStore.bedroomRemoteID }) {
                            RemotePopover(fixture: remote, store: store, runner: runner) { showing = false }
                        }
                    }
                    .position(x: screen.size.width / 2, y: screen.size.height * anchor)
            }
            .task { showing = true }
        }
    }

    @Test(arguments: [0.2, 0.5, 0.65, 0.9])
    func itFitsWhereverTheIconIs(_ anchor: Double) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(anchor: anchor))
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
        #expect(abs(popover.view.bounds.width - RemotePopover.width) < 1)
        let scroll = try #require(scrollView(in: popover.view))
        #expect(scroll.contentSize.height > 280)
        #expect(scroll.contentSize.height <= scroll.bounds.height + 1)
        #expect(window.bounds.contains(popover.view.convert(popover.view.bounds, to: window)))
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
