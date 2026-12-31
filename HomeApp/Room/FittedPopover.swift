import SwiftUI

extension MediaPopoverAnchor {
    /// Where a popover this tall points, from the icon's own corner; nil for the icon itself.
    @MainActor static func offset(from icon: CGRect, height: CGFloat) -> CGRect? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.compactMap(\.keyWindow).first else { return nil }
        let anchor = rect(for: icon, in: window.bounds.inset(by: window.safeAreaInsets), height: height)
        return anchor == icon ? nil : anchor.offsetBy(dx: -icon.minX, dy: -icon.minY)
    }
}

extension View {
    /// A popover that on iPhone opens where all of it fits, covering its icon if it has to (24, as
    /// the player does, 21d). `height` is its height with its arrow and margins; nil opens a
    /// plain popover.
    func fittedPopover<Popup: View>(isPresented: Binding<Bool>, height: CGFloat?,
                                    @ViewBuilder content: @escaping () -> Popup) -> some View {
        modifier(FittedPopover(isPresented: isPresented, height: height, popup: content))
    }
}

private struct FittedPopover<Popup: View>: ViewModifier {
    @Binding var isPresented: Bool
    let height: CGFloat?
    @ViewBuilder let popup: () -> Popup

    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    /// The anchor is in place, so the popover may open.
    @State private var placed = false
    @State private var anchor: CGRect?

    /// iPad has room beside any icon.
    private var fits: CGFloat? { widthClass == .compact || heightClass == .compact ? height : nil }

    func body(content: Content) -> some View {
        content
            .overlay {
                // Finds the icon's place only as its popover opens, so scrolling measures nothing.
                if isPresented, !placed, let fits {
                    GeometryReader { proxy in
                        Color.clear.onAppear {
                            anchor = MediaPopoverAnchor.offset(from: proxy.frame(in: .global), height: fits)
                            // The popover reads its anchor as it opens, so it has to be in place first.
                            Task { placed = true }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .popover(isPresented: Binding(get: { isPresented && (placed || fits == nil) }, set: { isPresented = $0 }),
                     attachmentAnchor: .rect(anchor.map { .rect($0) } ?? .bounds), content: popup)
            .onChange(of: isPresented) { _, showing in
                if !showing { (placed, anchor) = (false, nil) }
            }
    }
}
